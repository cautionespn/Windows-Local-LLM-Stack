<!--
  Generated from 30-windows-spec.md in the maintainer's private meta repository
  (Local-LLM-Stack-Meta) by tools/export_prompt.py. Do not edit here:
  change the spec there and export again.
-->

> **About this file.** This is the complete specification Windows-Local-LLM-Stack is built
> from: give it to Claude with an empty folder to rebuild the repository,
> or with this repository to change it. It names some companion documents
> (`01-shared-core.md`, `40-ci-and-testing.md`, `50-release-runbook.md`,
> `60-lessons-learned.md`, `80-backlog.md`). Those live in the maintainer's
> private meta repository. The rules they share with this spec are copied
> in below; the rest are the maintainer's working notes.

# 30 — Rebuild spec: Windows-Local-LLM-Stack (`llmstack-windows.ps1` v1.5.2)

**Use this prompt to rebuild the repository from an empty folder, or to change it.**
- Give the whole file to Claude with the instruction: *"Build (or update) the repository described here. Follow it exactly; where it is silent, ask."*
- It is self-contained. The `SHARED` blocks are kept identical to `01-shared-core.md`.
- **Option names.** The shared blocks write options as `--kebab-case`; this script uses PowerShell switches with the same meaning:

  | Shared block | This script |
  |---|---|
  | `--sync-models` | `-SyncModels` |
  | `--check-models` | `-CheckModels` |
  | `--refresh-catalog` | `-RefreshCatalog` |
  | `--refresh-catalog-apply` | `-RefreshCatalogApply` |
  | `--discover` | `-Discover` |
  | `--accept-new` | `-AcceptNew` |
  | `--adopt <tag>` | `-Adopt <tag>` |
  | `--adopt-fitting` | `-AdoptFitting` |
  | `--recommend` | `-Recommend` |
  | `--update` | `-Update` |
  | `--yes` | `-Yes` |

  The spelling applies **inside strings too**, including the generated NOTES (`Auto-added <date> by -RefreshCatalog ...`) and the `# --- Added by -AcceptNew on <date> ...` header. The REVIEW header written into proposals is `# --- Suggested by -RefreshCatalog: run -Adopt <tag>, or delete '# REVIEW: ' to adopt a row ---`, and a Pester test asserts its prefix. The adopt headers are `# --- Adopted by -Adopt on <date> ---` and `# --- Adopted by -AdoptFitting on <date> ---`. The proposal hints use `Compare-Object` and `Move-Item -Force`, and messages say `-SyncModels`.

| | |
|---|---|
| Repository | `cautionespn/Windows-Local-LLM-Stack` (public, GPL v3) |
| Current version | 1.5.2 (2026-12-14), tag `1.5.2` |
| Catalogue generation | 3.4.0 |
| Verified on | CI: real install, re-run, declining Docker Desktop, restart, benchmark, sync and uninstall on **Windows 11 Enterprise ARM64** (build 26200, `windows-11-arm`) and **Windows Server 2025 x64** (`windows-latest`, plus update); 94 Pester tests on 5.1 and 7 |
| Not verified | local SearXNG in Docker Desktop and the Docker Desktop install (hosted Windows runners cannot run Linux containers), real GPU hardware, Windows 11 x64 (no hosted runner) |

---

## 1. Objective

The deliverables are:
- one PowerShell script that provisions the stack on Windows 11;
- a GitHub-style README;
- workflows that lint the script, unit-test it with Pester, and **really install** it on hosted runners.

## 2. Target environment

- **Windows 11, amd64 and arm64.**
  - Refuse build < 22000 and server SKUs (ProductType ≠ 1).
  - `LLMSTACK_ALLOW_SERVER=1` accepts Server, for CI only.
- **Windows PowerShell 5.1 is the baseline**; the script also runs unchanged on 7.4+. Do not use:
  - `??` or `?:`
  - pipeline chains (`&&`, `||`)
  - `ForEach-Object -Parallel`
  - `-SkipHttpErrorCheck` or `-StatusCodeVariable`
  - `ConvertFrom-Json -AsHashtable`
  - 3-argument `Join-Path`
- **ASCII only**, in the script and the tests. 5.1 reads a file without a BOM as ANSI. CI enforces this.
- **Elevation.**
  - Install, update, uninstall, start and stop assert Administrator up front.
  - Catalogue writes need it too. A non-admin `-RefreshCatalog` fails when writing the proposal.
  - **`-SyncModels` does not need it.** Pulls and removals go through the Ollama service. Only replacing an outdated catalogue writes to the data folder. When that offer would be made and `Test-LlmDataWritable` is false, print the generation lines, then `Replacing it needs Administrator. To be offered the replacement, run -SyncModels from an elevated PowerShell. Carrying on with your catalogue.` and continue without asking.
  - `-Help` says: install, update, uninstall, start and stop need an elevated PowerShell; `-SyncModels` needs one only to replace an outdated catalogue.
  - `-Recommend`, `-Status` and `-Benchmark` don't.
  - Never self-elevate: a new window loses the output. Say how to open an elevated prompt instead.
- **Running it:** `powershell -ExecutionPolicy Bypass -File .\llmstack-windows.ps1`, or `Unblock-File` first, because of the Mark-of-the-Web.
- **Test hooks:**
  - `LLMSTACK_DATA_DIR` replaces `%ProgramData%\llmstack`.
  - `LLMSTACK_PROGRAM_DIR` replaces `%ProgramFiles%\llmstack`.
  - Build the default paths with `[IO.Path]::Combine`, not `Join-Path`, which fails on a missing drive.

## 3. Deliverables

1. **`llmstack-windows.ps1`:** one file, starting with a `<# ... #>` header and `[CmdletBinding()] param(...)`.
2. **`README.md`.**
3. **`tests/llmstack.Tests.ps1`:** Pester 6 (§14).
4. **`PSScriptAnalyzerSettings.psd1`:**
   - `Severity` Error and Warning.
   - It excludes only these rules, each with its reason:
     - `PSAvoidUsingWriteHost`: interactive coloured output, which tests read on stream 6.
     - `PSUseShouldProcessForStateChangingFunctions`: the script has its own confirmations.
     - `PSUseSingularNouns`: private helper names.
5. **Workflows:**
   - `.github/workflows/ci.yml`.
   - `.github/workflows/release-asset.yml`:
     - Reads the version with `grep "^\$Script:ScriptVersion = " | cut -d"'" -f2`.
     - Runs an ASCII check.
     - Attaches the script.
   - `.github/actionlint.yaml`: declares the `windows-11-arm` label, which actionlint 1.7.7 does not know.
6. **`LICENSE`:** GPL v3.
7. **`PROMPT.md`:** this file, exported with `tools/export_prompt.py` from the meta repo (a short preamble says the files it names live in the maintainer's private meta repo). Never edit it by hand; change this spec and export again.

## 4. Stack and why

| Component | How it runs |
|---|---|
| Ollama | Windows service `llmstack-ollama`, wrapped by **shawl**, virtual account `NT SERVICE\llmstack-ollama` |
| Open WebUI | Windows service `llmstack-openwebui` via shawl, virtual account `NT SERVICE\llmstack-openwebui`, uv-managed venv, Python **3.11 x64 on both architectures**. On ARM64 it runs under Windows' built-in x64 emulation, because Open WebUI pins packages with no `win_arm64` wheels (`opencv-python-headless`, `onnxruntime`, `ctranslate2`; every release failed to resolve on 2026-10-19). Ollama stays native ARM64, so inference speed is unaffected |
| SearXNG | **Docker Desktop** container: runs only after someone signs in. Or remote (`-SearxngUrl`), or off (`-NoWebSearch`) |
| shawl v1.9.0 | `shawl-v1.9.0-win64.zip` from GitHub (x64; runs under emulation on ARM64) |
| uv | latest `uv-x86_64-pc-windows-msvc.zip` / `uv-aarch64-pc-windows-msvc.zip` |

**Why these choices** (Chris decided the two marked):
- **Ollama has no Windows service mode.** `OllamaSetup.exe` is a per-user tray app. The portable `ollama-windows-<arch>.zip` is the documented basis for running it as a service.
- **Service wrapper: shawl** *(Chris)*. Rejected alternatives:
  - NSSM is unmaintained and flagged by Defender as a PUA.
  - Servy is heavier.
  - A scheduled task needs a stored password and restarts poorly.
- **SearXNG: Docker Desktop** *(Chris)*, with the sign-in limitation stated plainly. Rejected alternatives:
  - WSL cannot start from Session 0 (WSL#9231).
  - A Hyper-V VM needs Pro or higher and is heavy.
- **No winget.** It is unreliable on runners. Download pinned GitHub release assets with `curl.exe` and verify each against GitHub's published SHA-256 `digest`.

## 5. Ollama

**Download.**
- `https://github.com/ollama/ollama/releases/latest/download/ollama-windows-<arch>.zip`, or `.../download/v<ver>/...` with `-OllamaVersion`.
- On amd64 with an AMD GPU, also `ollama-windows-amd64-rocm.zip`.
- Asset metadata comes from `api.github.com`. Send `Authorization: Bearer $env:GITHUB_TOKEN` when set (CI); unauthenticated calls are limited to 60 an hour.
- The API call sends `User-Agent: llmstack-windows` with a 30 s timeout. If it fails, warn and download without a checksum.
- Downloads use `curl.exe -fL --retry 3 --max-time 3600`, with `--progress-bar`, or `-sS` when output is redirected.
- A checksum mismatch deletes the file and stops.
- The Ollama download is skipped when the installed version satisfies any `-OllamaVersion` pin; `-Update` forces it.

**Install.**
- Stop the service.
- **Delete `%ProgramFiles%\llmstack\ollama` and re-extract**; never overlay.
- Extract with `tar.exe -xf`. `Expand-Archive` on 5.1 is far too slow for 1.5 GB.

**Service** (§7, `Install-LlmService`):
- Exe `ollama.exe serve`, with cwd set to the Ollama directory.
- Env `OLLAMA_HOST=127.0.0.1:11434` and `OLLAMA_MODELS=%ProgramData%\llmstack\ollama\models`.
- After the service exists, `icacls <models> /grant "NT SERVICE\llmstack-ollama:(OI)(CI)M"`, and the same for `logs`.
- Start it, then wait up to 60 s for `/api/version`.

**PATH.** Add `%ProgramFiles%\llmstack\ollama` and `\bin` to the machine `Path`.

**The Ollama desktop app.**
- Its Startup shortcut (`C:\Users\*\AppData\Roaming\Microsoft\Windows\Start Menu\Programs\Startup\Ollama.lnk`) launches a server competing for port 11434.
- Offer to rename it to `Ollama.lnk.disabled-by-llmstack` and stop `ollama app`. `-Yes` never answers this.

**GPU drivers are never installed.** Report missing ones with a vendor link.

## 6. Open WebUI and SearXNG

**Open WebUI.**
- uv runs with `UV_PYTHON_INSTALL_DIR=%ProgramFiles%\llmstack\python`, `UV_CACHE_DIR=%ProgramData%\llmstack\uv-cache`, `UV_PYTHON_PREFERENCE=only-managed` and `UV_NO_PROGRESS=1`.
- Steps:
  1. `uv venv --python <request> %ProgramFiles%\llmstack\openwebui-venv`. `Get-LlmPythonVersion` returns the request: `3.11` on amd64, `cpython-3.11-windows-x86_64-none` on arm64.
     - `Test-LlmVenvMatches` reads the venv's `pyvenv.cfg`. On arm64 the `home` line must name an x64 Python (`x86_64`); on amd64 any venv matches. A missing `python.exe` or `pyvenv.cfg` never matches.
     - Install and `-Update` both call `Initialize-LlmVenv`. It creates the venv when there is none. When the venv doesn't match, as with a 1.0.2 native-ARM64 venv, it says so, removes the folder and creates it again. The folder holds programs only; Open WebUI's data lives in `%ProgramData%\llmstack\open-webui`.
  2. `uv pip install --python <venv>\Scripts\python.exe --upgrade torch --index-url https://download.pytorch.org/whl/cpu`
  3. `--upgrade-package open-webui "open-webui!=0.13.5"`. The requirement comes from `$Script:OpenWebUIRequirement`.
     - Open WebUI 0.13.5 (2026-11-25) crashes at import on Windows: `open_webui/utils/machines/managed.py` calls `tempfile.mkdtemp(..., dir='/tmp')`, and `/tmp` doesn't exist there (`FileNotFoundError: [WinError 3]`, both CI runners, 2026-11-28). 0.13.4 doesn't have that line (both wheels checked).
     - Excluding that one release keeps later releases flowing in, and on `-Update` it moves a venv already on 0.13.5 back to the newest good release. Re-check each new Open WebUI release; if a later one still has the line, add it to the exclusion.

**The secret key.**
- Never on the command line or in the service registry environment: `sc qc` and the registry are readable by any user.
- Open WebUI reads `.webui_secret_key` from its **working directory** when `WEBUI_SECRET_KEY` is unset. This was verified in open-webui 0.11.4's `__init__.py`.
- So write that file once (32 random bytes as 64 hex characters from `RandomNumberGenerator`) in `%ProgramData%\llmstack\open-webui`, and reuse it.
- That folder's ACL is `/inheritance:r`, granting `*S-1-5-32-544` (Administrators) F, `*S-1-5-18` (SYSTEM) F, and `NT SERVICE\llmstack-openwebui` M. Use SIDs so it works in every display language.

**The service.**
- `open-webui.exe serve --host 0.0.0.0 --port <port>`, with cwd set to the data folder.
- Env:
  - `DATA_DIR`
  - `HF_HOME=<data>\cache\huggingface`
  - `OLLAMA_BASE_URL=http://127.0.0.1:11434`
  - `ENABLE_WEB_SEARCH=true|false`
  - `PYTHONUTF8=1`
  - `WEB_SEARCH_ENGINE=searxng` and `SEARXNG_QUERY_URL=<url>/search?q=<query>`, unless web search is off.
- Depends on `llmstack-ollama`.
- Grant the account M on `<data>\logs` (for shawl) and on `<venv>\Lib\site-packages\open_webui\static`, which Open WebUI rewrites at every start.

**Firewall.** Rule `llmstack Open WebUI`: inbound TCP on the port, **Private profile only**. Recreate it on every install.

**SearXNG, local mode.**
- Settings are as on Ubuntu, written once.
- `%ProgramData%\llmstack\compose.yaml`:
  - project `llmstack`, service `searxng`, container `llmstack-searxng`
  - `docker.io/searxng/searxng:latest`, `restart: unless-stopped`
  - port `127.0.0.1:<port>:8080`
  - volume `<data>/searxng:/etc/searxng`, with **forward slashes**
- If Docker Desktop (`%ProgramFiles%\Docker\Docker\Docker Desktop.exe`) is missing, `Request-LlmDockerDesktop` asks **right after the install's go-ahead and before anything is configured**, so Open WebUI and `config.json` reflect the answer:
  - Explain WSL 2, the size, the restart, and the Docker Subscription Service Agreement (free for personal use and small businesses).
  - Ask separately; **`-Yes` never answers this**, and with no answer (EOF) it is no.
  - **No** sets `SearxngMode` to `off` for this run and later ones (it is saved in `config.json`), so Open WebUI gets `ENABLE_WEB_SEARCH=false` and no SearXNG URL, and later re-runs stop asking. It prints `Web search is off. To turn on local search later, re-run with -SearxngPort <port> (it asks about Docker Desktop again), or use -SearxngUrl. If Open WebUI has already run, also turn web search off under Admin Panel > Settings > Web Search: it applies these settings only on its first start.`
  - **Yes** keeps `local` and sets `$Script:InstallDockerDesktop`. At the SearXNG step, download `https://desktop.docker.com/win/main/<amd64|arm64>/Docker%20Desktop%20Installer.exe` and run `install --quiet --accept-license`. A non-zero installer exit only warns. Then say to sign out, start Docker Desktop and re-run. Open WebUI stays configured for local search, which starts working once SearXNG is up.
- Find the Docker CLI at `%ProgramFiles%\Docker\Docker\resources\bin\docker.exe`, falling back to PATH. Readiness means `docker info --format {{.OSType}}` succeeds.
- If Docker Desktop is installed but not running, start it through `explorer.exe`, which drops the elevated token, and poll every 3 s for up to 180 s.
- Then run `docker compose -f <file> up -d --remove-orphans`, and wait up to 60 s for SearXNG JSON.
- Tell the user to keep "Start Docker Desktop when you sign in" on.

**Web-search settings** are ConfigVars, applied at first launch only.

## 7. Services (shawl)

`Install-LlmService` recreates the service on every run, so changed settings always apply:
1. Stop the service, `sc.exe delete` it, and wait up to 30 s for it to disappear. If it doesn't, tell the user to close services.msc and Event Viewer.
2. `shawl add --name <n> --restart --stop-timeout 10000 --kill-process-tree --log-dir <data>\logs [--cwd ..] [--env K=V ...] [--dependencies ..] -- <exe> <args>`
3. `sc.exe config <n> start= auto obj= "NT SERVICE\<n>" DisplayName= "<display>"`. Each `key=` and its value are separate arguments.
4. `sc.exe description <n> "<text>"`
5. `sc.exe failure <n> reset= 86400 actions= restart/5000/restart/5000/restart/5000`

A virtual account exists only once its service does, so set the ACLs after creating the service.

## 8. Files and commands

| Path | Contents |
|---|---|
| `%ProgramData%\llmstack\config.json` | `WebUIPort`, `SearxngMode` (`local`/`remote`/`off`), `SearxngUrl`, `SearxngPort`, `ScriptVersion` |
| `%ProgramData%\llmstack\models.catalog` | catalogue |
| `%ProgramData%\llmstack\open-webui\` | data and `.webui_secret_key` (restricted); backups beside it as `open-webui.backup-YYYYMMDD-HHMMSS` |
| `%ProgramData%\llmstack\ollama\models\` | models |
| `%ProgramData%\llmstack\searxng\settings.yml`, `compose.yaml` | SearXNG |
| `%ProgramData%\llmstack\logs\` | shawl logs |
| `%ProgramFiles%\llmstack\{ollama,bin,python,openwebui-venv}` | programs; `bin` holds shawl, uv and the commands |
| `%ProgramFiles%\llmstack\llmstack-windows.ps1` | installed copy that the commands run |

**ACLs.**
- `%ProgramData%\llmstack` gets `/inheritance:r`, with Administrators and SYSTEM F and Users RX.
- Catalogue writes therefore need Administrator.
- Read-only modes without a catalogue use the built-in text in memory.

**Commands** (`bin\*.cmd`, ASCII, CRLF):
- Each runs `powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0..\llmstack-windows.ps1" <mode>`.
- `llmstatus` runs `-Status`, `llmstart` `-Start`, `llmstop` `-Stop`, and `llmupgrade` `-Update %*`.

## 9. Modes and parameters

**Modes:**
- `-Install` (default)
- `-Update`
- `-Status`
- `-Recommend`
- `-SyncModels`
- `-Benchmark`
- `-Uninstall`
- `-CheckModels`
- `-RefreshCatalog`
- `-RefreshCatalogApply`
- `-Adopt TAG[,TAG...]` (a string array)
- `-AdoptFitting`
- `-Start`
- `-Stop`
- `-Version`
- `-Help`

**Options:**
- `-SearxngUrl URL`
- `-SearxngPort N` (8888)
- `-NoWebSearch`
- `-WebUIPort N` (8080)
- `-Model TAG`
- `-NoModel`
- `-OllamaVersion X.Y.Z`
- `-Yes`
- `-Discover`
- `-AcceptNew`

**Validation.**
- At most one mode; none means `-Install`.
- `-OllamaVersion` matches `^\d+\.\d+\.\d+(-rc\d+)?$`.
- `-Model` matches `^[A-Za-z0-9][A-Za-z0-9._/-]*(:[A-Za-z0-9._-]+)?$`.
- `-SearxngUrl` and `-NoWebSearch` are mutually exclusive.
- Ports are 1–65535. `-WebUIPort` and `-SearxngPort` stay `[int]`, but "given" means bound: `$Script:Opt` holds the value when `$PSBoundParameters.ContainsKey(...)` and `$null` otherwise. `Invoke-LlmMain` validates every given port before dispatching, in every mode, so `-SearxngPort 0` and `-WebUIPort 65536` are rejected even with `-CheckModels`. `Resolve-LlmSettings` applies a port only when it is not `$null`.

**Implementation rules.**
- **Parameters** are copied once into `$Script:Opt`, and functions read only that. This avoids PSScriptAnalyzer's unused-parameter false positives and lets tests set options directly.
- **Errors.** `Stop-LlmStack "msg"` throws `"LLMSTACK: msg"`. Main catches it, prints `ERROR: msg` in red, and exits 1. Other errors also print their position. If the install had started, add the partial-state note and the log location. Functions never call `exit`.
- **Dot-sourcing.** The tests dot-source the script, so when it is dot-sourced it defines functions and runs nothing: `if ($MyInvocation.InvocationName -ne '.') { ... }`. Inside that block, set `Set-StrictMode -Version 2`, `$ErrorActionPreference='Stop'` and `$ProgressPreference='SilentlyContinue'`, then call `Invoke-LlmMain` in a try/catch. `Invoke-LlmMain` turns on TLS 1.2 before dispatching. `-Version` uses `Write-Output`; everything else uses `Write-Host`.
- **Native commands** run through `Invoke-LlmNative`, which returns `{Code, Output}`, or `Invoke-LlmNativeLive`, which streams output and returns the code. Both:
  - set `$ErrorActionPreference='Continue'` locally, because stderr under Stop is terminating on 5.1;
  - check `Get-Command` first, returning 9009 when the command is missing;
  - always call `curl.exe`, never `curl`, which is an alias on 5.1.
- **Prompts.** `Read-LlmAnswer` reads `[Console]::In.ReadLine()` when stdin is redirected, else `Read-Host`; EOF means no. `Confirm-Llm` and `Confirm-LlmInstall` (honours `-Yes`) sit on top of it.
- **Output.** `Write-LlmLine`, `Write-LlmLog` (`==> `), `Write-LlmWarn` and `Write-LlmOk` (`OK  `) all use `Write-Host`.

**Install flow.**
1. Settings.
2. Admin check.
3. System detection, the OS check and `curl.exe`/`tar.exe`/`icacls.exe`/`sc.exe` checks.
4. The report.
5. Port checks (`Get-NetTCPConnection`). Check the WebUI port, **11434**, and the SearXNG port in local mode. Holders that look like ours are not warned about: `python`, `open-webui`, `ollama` and `shawl`; and for SearXNG, `docker`, `wslrelay` and `com.docker`.
6. The model choice.
7. `Confirm-LlmInstall`.
8. `Request-LlmDockerDesktop` (local mode with Docker Desktop missing only; see §6).
9. The Ollama app conflict.
10. Directories and the data-root ACL.
11. The catalogue and config.
12. shawl.
13. Ollama.
14. Open WebUI.
15. SearXNG (installing Docker Desktop here if the answer was yes).
16. Commands and PATH.
17. The model pull, through `Invoke-LlmGuardedPull`: on Ctrl-C it prints `Pull interrupted. Re-run to resume the download.`
18. Wait up to 420 s for Open WebUI.
19. The summary, with the sign-in note in local mode.

**`Invoke-LlmGuardedPull -Tag <t> -InterruptMessage <m>`** runs `ollama pull` through `Invoke-LlmNativeLive` and returns its exit code. It wraps the call in `try { ...; $done = $true } catch { $failed = $true; throw } finally { if (-not $done -and -not $failed) { Write-LlmWarn $m } }`. A pipeline stop (Ctrl-C) skips `catch` and runs `finally`, so only an interruption prints the message; an ordinary error is rethrown silently. The install uses it; `-SyncModels` uses `Invoke-LlmResumingPull` (see the sync section) with the shared message.

**`-Update`:**
- Stop Open WebUI and back up the data.
- Force Ollama.
- `Initialize-LlmVenv` (a mismatched venv is rebuilt), then upgrade the packages, then start the service even if the upgrade failed.
- Docker Desktop running: `compose pull` and `up -d`.
- Wait 300 s.
- Report the catalogue age, run `-CheckModels`, and print the daily pick.

**`-Uninstall`.** Begin, then six steps, each asking:
1. The services and the firewall rule.
2. The SearXNG container and image, if Docker Desktop is running.
3. `%ProgramFiles%\llmstack`, with its PATH entries.
4. Data (twice), then the backups.
5. Models.
6. The rest of the data folder; then remove it if empty.

GPU drivers and Docker Desktop are never touched.

**`-Benchmark`.** As on Ubuntu, using `Invoke-RestMethod`; read `size`/`size_vram` from `/api/ps` `models`.

<!-- SHARED:sync -->
### `--sync-models` (shared contract)

This mode brings installed models in line with the current picks. **The safety property is order: every chosen pull must succeed before anything is removed.** Every change needs a yes, every prompt defaults to no, and bare Enter means no.

1. **Daemon check.** `ollama list` must succeed. Otherwise say "Cannot reach Ollama. Start the stack (llmstart), then re-run. Nothing was changed." and exit 1.
2. **Catalogue lineage.** If the `Catalogue-Generation` marker is missing or older than the built-in generation:
   - Explain that newer models will not appear until the catalogue is replaced.
   - Say that a backup is kept and hand-added rows can be copied back.
   - Say that adding the current marker line stops the offer.
   - Then ask "Back up your catalogue and replace it with the built-in one?"
3. **Picks.** Compute every role's pick and collapse them to one line per unique tag, listing every role it serves. Treat a tag with no `:` as `:latest` everywhere. Show each pick as:

   ```
     <tag padded 30> <size> GB  <arch>  <state>  <roles>
   ```

   The state is one of:
   - `not installed`
   - `current`: the `ollama list` ID matches what the registry serves for the tag, asked with `Accept: application/vnd.ollama.manifest.list.v2+json, application/vnd.docker.distribution.manifest.v2+json`:
     - a **single manifest**: the ID equals the first 12 hex characters of its SHA-256;
     - a **manifest list** (a body with a `"manifests"` array and the media type `application/vnd.ollama.manifest.list.v2+json`, one entry per build, such as GGUF for llama.cpp and MLX safetensors): the ID equals the first 12 hex characters of **any** entry's digest. Ollama pulls one entry of its own choosing (MLX on deepthought with Ollama 0.40.22) and its ID is that entry's digest, so any entry is a current build of the tag.
   - `outdated`: no match.
   - `unchecked`: the registry was unreachable, the manifest could not be fetched, or a list had no entry digests.

   Before macOS 3.11.2 and Ubuntu and Windows 1.5.2 the check asked for the Docker manifest only. For a tag the registry also serves as a list, that is the GGUF entry, so an MLX pull was always `outdated` and its update downloaded nothing (deepthought, LLM-019 to LLM-021, 2026-12-14: Ollama 0.40.22 pulled `qwen4:35b-a3b` as MLX, ID `8669a5d169d3`, the list's second entry). Registry probes and the refresh's alias IDs still ask for the Docker manifest only.

   If no role has a pick, warn "Nothing in the catalogue fits this machine, so there is nothing to sync." and exit 0, before any registry check.

   Otherwise check reachability once. If the registry is unreachable, print "(Registry unreachable: installed picks were not checked for newer builds.)" and carry on.

   Then print the **pending suggestions** report (registry block), which also follows the "Nothing in the catalogue fits" warning.
4. **Choose.** Go through the picks in order:
   - For each `not installed` pick: "Pull <tag> (about <size> GB) for: <roles>?"
   - For each `outdated` pick: "Update <tag> for: <roles>? Your build is older than the registry's (download up to <size> GB)."
5. **Removal candidates** are installed models that are no current pick. Declining a pick's pull never makes it a removal candidate. If nothing is chosen and there are no candidates, say "Nothing to do: ..." and exit 0.
6. **Disk check.** Updates count at full size. If free disk is less than the chosen sizes plus 10 GB:
   - Warn, and say "Nothing was changed. To free space first, run --sync-models again, decline every pull, and answer yes to the removals you want."
   - Exit 1.
7. **Pull** everything chosen. On Ctrl-C during a pull or a resume pause, say "Pull interrupted. Nothing was removed. Re-run to resume the download." and stop: bash traps `INT`; PowerShell, where a stop skips `catch` but runs `finally`, prints it from a `finally` guarded by "not done and no ordinary error", around the whole resume loop. If any pull fails, list the failures, say "no models were removed", and exit 1.

   **Resume a cut-off pull.** When a pull fails, probe its tag's manifest once with the registry check. Only a 200 means the download was cut off; then pull the tag again automatically, measuring how much Ollama has saved between attempts. Any other answer stops resuming that tag at once.
   - **Saved progress** is read from the `blobs` folder of the platform's model store; each spec names the store and how it is read. It is the sizes of finished blob files (read so that the user's environment can't rescale them: GNU `ls` obeys `BLOCK_SIZE` and `LS_BLOCK_SIZE`) (`sha256-` and 64 hex digits, no suffix) plus the `Completed` values in Ollama's part files (`sha256-<64 hex>-partial-<n>`, one JSON object each). Ollama discards the bytes of a reset connection and saves a part's progress only when its connection ends cleanly or the pull stops, so this is exactly what the next attempt keeps. It is Ollama's internal format, not an API (checked against `server/download.go` on main, 2026-10-19). If the folder is missing or can't be read, or a part file has no `Completed` number, progress is **unknown**.
   - Measure before the first attempt and after each failed one, then print one line and pause before the next attempt. Amounts are `<x.x> GB` (10^9 bytes), or `<n> MB` under 1 GB:
     - progress grew: "Attempt <n> was cut off; <amount> more is saved. Resuming in <pause> s (Ctrl-C stops)."
     - no growth: "Attempt <n> was cut off and saved nothing new (<k> of 3 in a row). Resuming in <pause> s (Ctrl-C stops)." On the third such attempt in a row, print "No progress in 3 attempts in a row; giving up on <tag> for now." instead, and stop. Growth resets the count.
     - unknown (before or after the attempt): "Attempt <n> of 10 was cut off (saved progress can't be read here). Resuming in <pause> s (Ctrl-C stops)." On the tenth attempt or later (attempts are counted from the first, known progress included), print "Giving up on <tag> for now after <n> attempts." instead, and stop.
   - A tag that stops resuming is a failed pull. There is no cap while progress grows; the download's size bounds it.
   - Constants: `RESUME_STALL_LIMIT=3`, `RESUME_BLIND_LIMIT=10`, `RESUME_PAUSE_S=10` (PowerShell: `$Script:ResumeStallLimit`, `$Script:ResumeBlindLimit`, `$Script:ResumePauseS`). Test hook: `LLMSTACK_RESUME_PAUSE=<seconds>` replaces the pause when it is all digits, with nothing else (not even a trailing newline); anything else is ignored. It is not in the help.

   **Say why each pull failed.** Ollama's own error does not tell a missing tag from a dropped connection, so probe each failed tag's manifest once with the registry check (the same endpoint and timeout) and print it with a reason:
   - 200: `download failed (the tag is in the registry)`
   - 404: `tag not found in the registry`
   - anything else: `registry unreachable`

   Then print one hint for each reason that occurred, in that order:
   - "The registry has the tag, so the download itself was cut off. A VPN, proxy or security software between this machine and the registry may be resetting long downloads. Downloaded parts are kept, so re-running resumes them."
   - "Check the tag at https://ollama.com/library."
   - "The registry did not answer. Check this machine's network, then re-run."

   Never suggest checking the tag when the registry served it (MBP5800, 2026-10-05: Zscaler reset every blob download while the manifests loaded, and the old message blamed the tags).
8. **Remove**, one model at a time:
   - Show the model's name and size.
   - If `ollama show` lists an `embedding` capability, warn that Open WebUI may use it for document search.
   - Ask "Remove <model>?"
9. **Summary.** Print a `SYNC COMPLETE` banner, then the Pulled, Updated, Removed and "Kept, not a current pick" lists, each showing `(none)` when empty. If anything was removed, add a reminder to choose a new default model in Open WebUI.

When stdin is a list of answers, as in tests, loops that prompt must not consume that list. In bash, iterate over fd 3.
<!-- /SHARED:sync -->

**Resuming on Windows.** The store is `$Script:ModelsDir` (`%ProgramData%\llmstack\ollama\models`), read directly.
- `Get-LlmSavedBytes` reads its `blobs` folder with `Get-ChildItem -LiteralPath -File`. Finished blobs count by `Length`; part files go through `ConvertFrom-Json` and count by `Completed`. It returns a `[long]`, or `$null` when progress is unknown: a missing folder, an access error, or a part file with no numeric `Completed`.
- `Invoke-LlmResumingPull -Tag <t> -InterruptMessage <m>` runs the attempts with `Invoke-LlmNativeLive` and `Start-Sleep`, and returns 0 or the last exit code. The whole loop sits inside the same `try`/`catch`/`finally` guard as `Invoke-LlmGuardedPull`, so Ctrl-C during a pause prints the message too.
- `-SyncModels` uses `Invoke-LlmResumingPull`. The install's single pull keeps `Invoke-LlmGuardedPull`.
- `Format-LlmBytes` formats an amount as the contract says.

<!-- SHARED:registry -->
### Registry checks and catalogue maintenance (shared contract)

**Endpoint.** `https://registry.ollama.ai/v2/library/<name>/manifests/<tag>`, with header `Accept: application/vnd.docker.distribution.manifest.v2+json`.
- 200 means live and 404 means dead; no auth is needed.
- Any other status, a timeout or a network error means **unknown**.

**Fail-soft, always.**
- An unknown never changes the catalogue.
- Every call has a timeout of 8–15 s.
- Reachability is checked once up front by probing `llama3.3:70b`. **Any 200 or 404 counts as reachable**, so the check survives that tag being retired. If the registry is unreachable, the mode reports that and exits 0 with nothing written.
- CI depends on this.

**`--check-models`.**
- Probes every tag and prints a LIVE/DEAD/???? line for each, then a summary.
- **Only if at least one VERIFIED value changes** (200 sets `yes`, 404 sets `no`), it takes a timestamped backup (`models.catalog.backup-YYYYMMDD-HHMMSS`) and rewrites the file.
- Otherwise, if any tag is dead, it points at `--refresh-catalog`.

**`--refresh-catalog`.** Writes `models.catalog.proposed` beside the live file and never touches the live file.
- Walk the live file **in order**. Comments and blank lines pass through untouched, so headings keep their rows.
- A live row is rewritten with `VERIFIED=yes`. MIN_RAM, ARCH, ROLE and NOTES are preserved verbatim; they are human judgment.
- A dead row is commented out **in place**: `# DEAD (404 at registry, review/remove): <row with VERIFIED=no>`.
- An unknown row passes through unchanged.
- **Candidates come from the tags each family actually publishes.** The registry has no tag-list endpoint (`/v2/library/<name>/tags/list` returns 404; checked on deepthought, 2026-11-28, LLM-017), so the source is the family's tags page, `https://ollama.com/library/<family>/tags` (timeout 15 s). Collect every `href="/library/<family>:<tag>"` on it.
  - The page is HTML, so it is fail-soft. For a catalogue family whose page can't be fetched or lists no tag at all, fall back to probing `<family>:<size>` and `<family>:<size>-instruct` for the sizes 1.5b 3b 4b 7b 8b 9b 11b 12b 14b 22b 27b 30b 32b 34b 70b 72b. A page that loads but whose tags are all removed by the filter below (only `latest`, say) simply has nothing new: no fallback.
  - Print one progress line per family: `  [<i>/<n>] <family>: <k> new candidate(s)`. After a fallback the line continues `. Tags page unavailable for <family>; probed common sizes instead.`; a discovered family whose page can't be read prints `  [<i>/<n>] <family>: tags page unavailable`.
- **One candidate per model, not one per build.** From a page's tags:
  1. Drop `latest`.
  2. Drop every **hosted** tag: one with a `-`-separated token `cloud` (`cloud`, `27b-cloud`, `1017-cloud`). It runs on ollama.com, not on this machine, and its 0.1 GB manifest "fits" any machine (deepthought, 2026-12-14).
  3. Drop every tag with a **build token**. Split the tag on `-`; a build token matches, case-insensitively, `q[0-9].*`, `iq[0-9].*`, `int[0-9].*`, `f16`, `f32`, `fp8`, `fp16`, `fp32`, `bf16`, `nvfp4`, `mxfp8`, `qat`, `mlx.*`, `mtp.*` or `dflash.*`. So `27b-coding-mtp-q4_K_M`, `35b-a3b-mlx-bf16`, `125b-mlx`, `35b-a3b-int8`, `26b-a5b-iq4_NL`, `40b-a2b-qat-int4` and `12b-it-qat` are dropped, and `35b-a3b-coding` is kept. Before macOS 3.10.0 and Ubuntu and Windows 1.4.0, `int*`, `iq*`, `f16`/`f32`/`fp8`/`fp32` and `qat` were not build tokens, so `qwen3.5:35b-a3b-int8` (37.8 GB) became a live row and outranked `qwen3.6:35b-a3b` (23 GB) on size alone (deepthought, 2026-12-14).
  4. If nothing survives step 3, keep instead the tags whose only build token is a final `q4_K_M` (`qwen3.8-flash-next` publishes only builds such as `125b-a6b-q4_K_M`, 2026-11-28).
  5. Probe each survivor's manifest, longest tag first; only a 200 counts. Skip a tag already in the catalogue or already suggested, and skip a tag whose manifest ID (the first 12 hex characters of the SHA-256 of the manifest served for the Docker media type only) equals that of a catalogue tag or `# REVIEW:` suggestion of the same family, or of a candidate already kept: it is an alias (`qwen3.6:35b` serves the same model as `qwen3.6:35b-a3b`). Longest-first keeps the more explicit name. Pending suggestions must seed the IDs, or the alias of a suggestion still waiting for review is suggested on the next refresh (independent review, 2026-11-28).
  6. Skip a tag that is **another build** of a model already present. Its **model key** is the part after the colon, split on `-`, with build tokens and the tokens `it` and `instruct` removed (case-insensitive), the rest joined by `-`. A candidate is skipped when its model key equals that of a **different** tag that is a catalogue tag or `# REVIEW:` suggestion of the same family, or a candidate already kept: `gemma4:26b-a4b` beside the catalogue's `gemma4:26b-a4b-it-qat`, `qwen3.6:27b` beside a suggested `qwen3.6:27b-instruct`. Different manifests are not enough to make two builds two models. When several seeded tags share a key, the first in catalogue order (catalogue rows, then pending suggestions, then kept candidates) holds it, so two pending builds of one model can't block each other. Every pending suggestion seeds the keys, including those re-vetted under `--accept-new` (only the alias IDs leave those out), so a pending `27b` is accepted and a longer `27b-instruct` on the same page is skipped, not the reverse (independent review, 2026-12-14).
  - Families are always read from the live catalogue file: a family whose rows were all rejected or are dead is still scanned, so its models can come back (independent review, 2026-12-14). Tags, alias IDs and model keys come from the re-vetted proposal.
  - A `# REVIEW:` line is matched by its trimmed tag everywhere (suggested-before checks, `--adopt`, the report), as the catalogue allows padded fields.
- **`--discover`** also reads `https://ollama.com/library?sort=newest` (timeout 15 s) and takes the first `DISCOVER_NEWEST=60` distinct family names (`$Script:DiscoverNewest` on Windows) not already in the catalogue. Each is handled exactly like a catalogue family, except that a family whose tags page fails yields nothing (no size fallback: it would cost about 30 probes per family). A family does **not** need a `:latest` tag; requiring one hid `qwen3.8-flash-next` (LLM-016). The scrape is fragile HTML, so it is wholly optional and fail-soft: if the index can't be fetched, say "Could not fetch the library index; skipping discovery." and carry on.
- **Every field of a candidate is filled in by the program** (Chris, 2026-11-28: suggestions must not need hand-editing):
  - **SIZE** is the sum of the `size` fields of the manifest's config and layers, in GB (10^9 bytes), rounded **up** to one decimal place (22,621,314,381 bytes → `22.7`). If it can't be read, `REVIEW`.
  - **MIN_RAM** is the smallest machine class in `4 8 16 24 32 48 64 96 128 192 256 512` (GB) with SIZE ≤ 72% of the class (`MIN_RAM_FIT_PCT=72`; `$Script:MinRamFitPct` on Windows). This reproduces every built-in row (2.2→4, 3.4→8, 6.6 and 7.6→16, 15 and 16→24, 18 and 23→32), and CI checks that it still does. Above 512 GB, or with SIZE `REVIEW`, it is `REVIEW`.
  - **ARCH** is `moe` when a `-`-separated token of the tag matches `a<digits>b` (`35b-a3b`, `26b-a4b-it-qat`) or when the `arch` shown on the tag's page, `https://ollama.com/library/<family>:<tag>`, contains `moe` (`qwen35moe`). Otherwise `dense`. The page's `arch` names some MoE models without "moe" (`gemma4`, `gpt-oss`, `qwen4exp`, checked 2026-11-28), so such a model counts as dense: the stricter choice, since the dense speed gate then applies. The page is read only when the tag has no `a<digits>b` token. Parse the `arch` value as the text of the span that follows `<span class="hidden sm:block">arch</span>`, allowing whitespace and line breaks between and inside the spans, and trim it: a line break must never reach NOTES (independent review, 2026-11-28).
  - **ROLE** comes from the family page, `https://ollama.com/library/<family>`, whose capability badges are spans with class `bg-indigo-50` reading `vision`, `tools`, `thinking`, `audio` or `embedding` (checked 2026-11-28):
    - a family with the `embedding` capability yields **no** candidates;
    - a **coding model** gets one row, role `coding`. It is one whose family or tag contains `coder`, `coding` or `devstral`, or has a token (splitting on `-`, `:` and `.`) that begins with `code`: `qwen3-coder`, `starcoder2`, `codestral`, `codellama`, `north-mini-code-1.0`, `qwen3.6:27b-coding`. Before macOS 3.10.0 and Ubuntu and Windows 1.4.0 only `coder`, `codestral` and `devstral` counted, so `qwen3.6:27b-coding` became daily, vision and reasoning rows (deepthought, 2026-12-14);
    - any other gets a `daily` row, plus a `vision` row when the family lists `vision` and a `reasoning` row when it lists `thinking`, in that order;
    - if the family page can't be read, the candidate gets a `daily` row only and NOTES say `capabilities unknown`; with `--accept-new` such a family's candidates stay comments, because their roles may be incomplete.
  - **NOTES** is `Auto-added <YYYY-MM-DD> by --refresh-catalog (arch <page arch, trimmed, or "from tag" or "unknown">; <capabilities, comma-separated, or "no capabilities listed" when the page lists none, or "capabilities unknown" when it can't be read>). Edit freely.`
  - VERIFIED is `yes`.
- One row per role, so one candidate can give up to three lines.
- **Without `--accept-new`**, each row is appended **only as a comment**: `# REVIEW: <MIN_RAM>|<tag>|<SIZE>|<ARCH>|<ROLE>|yes|<NOTES>`.
  - The first one is preceded by `# --- Suggested by --refresh-catalog: run --adopt <tag>, or delete '# REVIEW: ' to adopt a row ---`. No second `# --- Suggested by --refresh-catalog` header is ever added (an older header, of any wording, counts).
  - A tag already present in a `# REVIEW: <anything>|<tag>|` line (the old all-REVIEW form included) is not suggested again.
- **With `--accept-new`** (refresh modes only; `-AcceptNew` on Windows), candidates from the catalogue's **own families** become **live rows**, appended under `# --- Added by --accept-new on <YYYY-MM-DD>: generated rows, edit freely ---`. Candidates found by `--discover` are still only `# REVIEW:` comments: an unfamiliar family must not become a pick unseen.
  - Pending `# REVIEW:` tags of the catalogue's own families are vetted again (not skipped as "already suggested"), and when one is accepted every `# REVIEW:` line for its tag is removed. A pending tag that is not accepted (gone from the page, no longer live, SIZE or MIN_RAM `REVIEW`) keeps its existing comment and gets **no** new one, so comments never pile up.
  - Pending tags of the family that are not on this run's candidate list still seed the alias IDs, so the alias of a pending tag that has dropped off the page is not accepted beside it.
  - A candidate whose SIZE or MIN_RAM is `REVIEW` is never made live; it stays a `# REVIEW:` comment.
  - Picks stay "the largest that fits", so an accepted model can become a pick. That is the point of the switch, and why `--refresh-catalog-apply` still shows the diff and asks once, defaulting to no.
- **Generated rows are re-vetted on every refresh** (with or without `--accept-new`). A live row whose NOTES still read as generated — they begin `Auto-added ` and end `Edit freely.` — is the program's, not a person's, so the current candidate rules apply to it again. It needs no network. Walking the file in order, such a row is commented out in place as `# REJECTED (<reason>): <row as read>` when:
  - its tag is hosted: reason `hosted on ollama.com, not local`;
  - its tag has a build token, other than a lone final `q4_K_M` (the form step 4 keeps for a family that publishes only builds): reason `a build, not a separate model`;
  - its model key equals that of a kept live row of the same family with a different tag — any row a person wrote (wherever it is in the file), or a generated row earlier in the file that was not rejected: reason `another build of <that tag>`;
  - it is a coding model and its ROLE is not `coding`, or it is not a coding model and its ROLE is `coding`: reason `role <ROLE> does not fit this model`.

  A rejected row is not probed. A row whose NOTES a person has changed is never re-vetted: it is human judgment. A tag with no row left live counts as **absent** for this run's candidates, so a model the rules still allow comes back correctly in the same run (`qwen3.6:27b-coding` returns as one `coding` row: live with `--accept-new`, else a `# REVIEW:` comment). Before macOS 3.10.0 and Ubuntu and Windows 1.4.0 nothing re-checked generated rows, so the 3.9.0 rules' mistakes stayed live (deepthought, 2026-12-14).
- **Pending suggestions are re-vetted the same way.** A `# REVIEW:` line is dropped from the proposal when its tag is hosted, has a build token (the same lone-`q4_K_M` exception), already has a live row (so a tag half-adopted by hand is not counted forever), or has the model key of a live row of its family with a different tag, or when its ROLE is not `REVIEW` and does not fit the coding rule. A tag whose lines are all dropped counts as absent, so it is suggested again, correctly, if the rules still allow it. These lines are generated comments, so nothing a person wrote is lost.
- The proposal's summary line reads `Summary: <live> live, <dead> dead, <s> new suggestion(s) added as "# REVIEW:" comments, <a> new live row(s), <r> generated row(s) rejected, <p> suggestion line(s) dropped.`
- The proposal leaves `Last-Updated` alone.
- Field trimming must not mangle apostrophes. In bash that means parameter expansion, never `xargs`.

**`--refresh-catalog-apply`.**
- Builds a proposal **in this run**. A leftover `.proposed` file from an earlier run is never applied, notably when the registry is now unreachable.
- **When the proposal is identical to the live file** (compared line by line with carriage returns removed, so a missing final newline or CRLF line endings don't count as a change), it prints `No changes: the proposal matches your catalogue.` and asks `Mark the catalogue as reviewed today (sets Last-Updated)?`, defaulting to no. On yes it backs up and sets `Last-Updated` to today, nothing else. Either way it deletes the proposal. Before macOS 3.10.0 and Ubuntu and Windows 1.4.0 it showed an empty diff, asked to replace the file with itself, and stamped the date as if rows had been reviewed (deepthought, 2026-12-14).
- **Setting `Last-Updated`** (here, on any confirmed apply, and on `--adopt` and `--adopt-fitting`) replaces the `# Last-Updated:` line, or adds `# Last-Updated: <today>` as the first line when the file has none, so the success message is always true.
- Otherwise it shows the diff and asks, defaulting to no.
- On yes: backs up, replaces the live file, sets `Last-Updated` to today, and deletes the proposal.

**`--adopt <tag>`** (`-Adopt <tag>` on Windows) makes pending suggestions live, by name. It is how a `--discover` find becomes a pick: a person names it, so no unfamiliar family becomes a pick unseen.
- It is a mode of its own. It takes one or more tags, by repeating the option or separating tags with commas (on Windows, a string array). `--discover` and `--accept-new` do not apply to it. A value that leaves no tag (`,`, a blank) stops with `--adopt needs a tag` and exit 1.
- On Windows, it checks that it can write the catalogue (Administrator) before showing the diff or asking.
- Every `# REVIEW:` line of each named tag is taken. A tag is refused, with its reason, when:
  - it has no `# REVIEW:` line: `not a pending suggestion`;
  - it already has a live row: `already in the catalogue`;
  - any of its lines has MIN_RAM, SIZE, ARCH or ROLE `REVIEW`: `has unfilled fields; run --refresh-catalog first, or edit the row by hand`;
  - it is hosted, or has a build token (the same lone-`q4_K_M` exception): the re-vetting reason.

  If any tag is refused, it prints every refusal, changes nothing, and exits 1, so a typo can't half-apply a list.
- It needs no network: the suggestion was vetted when it was made, and `--check-models` or a refresh re-checks it later.
- The new catalogue removes the tags' `# REVIEW:` lines and appends their rows as live rows, unchanged and in the order they appeared, under `# --- Adopted by --adopt on <YYYY-MM-DD> ---`. NOTES stay as generated, so later refreshes re-vet these rows like any other generated row.
- It shows the diff and asks `Adopt <n> model(s) into the live catalogue?`, defaulting to no. On yes it backs up, replaces the live file, sets `Last-Updated` to today (a person chose these rows), and prints the **pick changes** (below). On no nothing changes and it exits 0.

**`--adopt-fitting`** (`-AdoptFitting` on Windows) adopts, in one step, every pending suggestion that could be picked on this machine (Chris, 2026-12-14: "is there a way to adopt all at once?"). It is a mode of its own and takes no value. The adopt modes refuse to be combined with any other mode (`--help` and `--version` included), or with each other, stopping with `Choose one mode` and exit 1 before anything else runs, on every platform; an option's value (`--model --status`) is not a mode (the bash scripts otherwise let the last mode win, which here would silently drop a list of named tags).
- It detects the machine as `--recommend` does, then takes every tag in the report's "Would fit" list, which by construction holds only tags `--adopt` would accept.
- When no tag qualifies it prints `No pending suggestion fits this machine; nothing to adopt.` and exits 0, changing nothing.
- Otherwise it prints `These <n> model(s) fit this machine:` and one line per tag, `  <tag> (<size> GB, <arch>, <roles>)`, then writes the catalogue exactly as `--adopt` with those tags would (same header, `# --- Adopted by --adopt-fitting on <YYYY-MM-DD> ---`), shows the diff, asks the same question, and on yes prints the pick changes.
- Adopting by size alone can put an unfamiliar model in place of a curated pick, because each role picks the largest that fits; the pick changes are printed so that is never silent.

**Pick changes.** After a confirmed `--adopt` or `--adopt-fitting`, the script computes each role's pick before and after the change, on this machine, and prints:

```
Picks on this machine:
  daily:     qwen3.6:35b-a3b -> qwen4:35b-a3b
  reasoning: qwen3.8:27b (unchanged)
  ...
Run <script> --sync-models to pull the new picks.
```

Roles are listed in the usual order; a role with no pick shows `(none)`, so `(none) -> <tag>` and `<tag> -> (none)` are possible. The last line is printed only when at least one pick changed; otherwise it prints `No pick changed.`

**Pending suggestions.** `--recommend` (after its picks) and `--sync-models` (after its picks in step 3, or after its "Nothing in the catalogue fits" warning) count the `# REVIEW:` lines in the live catalogue. When there are any, they print:

```
<n> suggested model(s) in the catalogue await review (# REVIEW: lines). They are never picked until reviewed.
  Would fit this machine: <tag> (<size> GB), <tag> (<size> GB)
  To adopt one: run <script> --adopt <tag>, or delete the leading "# REVIEW: " from its rows in <catalogue path>.
  To adopt every one that would fit: run <script> --adopt-fitting.
  <k> of them are from families already in your catalogue: <script> --refresh-catalog-apply --accept-new adopts those.
```

When none of them fits, the lines after the count are replaced by:

```
<n> suggested model(s) in the catalogue await review (# REVIEW: lines). They are never picked until reviewed.
  None of them fits this machine: <reasons>.
  Nothing to do: they stay in the catalogue as comments.
```

- `<n>` counts distinct tags, not lines (one tag can have a line per role).
- "Would fit" lists distinct tags, in catalogue order, with a line whose SIZE and MIN_RAM are numeric, whose ARCH is `moe` or `dense` and ROLE is not `REVIEW` (the fields `--adopt` needs), whose SIZE is within the budget and MIN_RAM at most the system RAM, and, when the ARCH is `dense` and the platform has a dense cap, whose SIZE is within that cap. Those are the gates a pick must pass, so a tag listed there could be picked once adopted. Any tag `--adopt` would refuse is left out too (hosted, a build, already live, or with any unfilled line), so "Would fit" and `--adopt-fitting` always name the same tags (independent review, 2026-12-14). Fields are compared case-sensitively, as written in the catalogue. The line is omitted when none fits.
- The `--adopt-fitting` line is printed only when the "Would fit" line is.
- **When none fits**, the `--adopt <tag>`, `--adopt-fitting` and `<k>` lines are left out, because following any of them would add rows that are never picked here. Before macOS 3.11.1 and Ubuntu and Windows 1.5.1 the report still offered `--adopt`, and the `--adopt-fitting` that followed found nothing (deepthought, 2026-12-14). `<reasons>` gives each pending tag one reason, the first of these that applies, counted and joined by `, ` in this order:
  1. `can't be adopted`: hosted, a build, or already live (the refusals of `--adopt` other than unfilled);
  2. `is not filled in` / `are not filled in`: any of its lines has an unfilled field, as for "Would fit";
  3. `needs more memory` / `need more memory`: its first line's MIN_RAM is above the system RAM;
  4. `is over the model budget` / `are over the model budget`: its first line's SIZE is above the budget;
  5. `is dense and over the dense cap` / `are dense and over the dense cap`: its first line is dense and its SIZE is above the dense cap.

  The singular form follows a count of 1: `None of them fits this machine: 2 need more memory, 1 is dense and over the dense cap.` A tag that passes all five (none can, while "Would fit" is empty) counts as `can't be adopted`. "First line" means in catalogue order.
- `<k>` counts the distinct pending tags whose family has a live row. That line is printed only when `<k>` is above 0. Before macOS 3.10.0 and Ubuntu and Windows 1.4.0 the report offered `--accept-new` for every suggestion, though by design it never adopts a `--discover` find, so following it changed nothing (deepthought, 2026-12-14).
- `<script>` is the script's name as invoked (`$SCRIPT_NAME`; on Windows `.\llmstack-windows.ps1`, with `-Adopt <tag>`, `-AdoptFitting` and `-RefreshCatalogApply -AcceptNew`).
- Nothing is printed when there are no `# REVIEW:` lines. This is the only place these suggestions surface; before it, a confirmed apply added them and nothing said so (deepthought, 2026-11-28, LLM-016).

**`--update`** runs `--check-models` after updating.
<!-- /SHARED:registry -->

Registry probes use `curl.exe -s -o NUL -w "%{http_code}"`. Manifest IDs come from `Get-FileHash -Algorithm SHA256` of the downloaded manifest. Tags pages and the `library?sort=newest` index are read from the output of `curl.exe -s -f --max-time 15` (`Get-LlmWebPage`); manifest bodies are downloaded with `curl.exe -s -o <temp file> -w "%{http_code}" --max-time 15` (`Get-LlmManifest`), hashed with `Get-FileHash`, and their sizes summed as `[long]` and formatted with `InvariantCulture`.

## 10. Hardware detection and sizing (Windows)

Every probe is one small function, so tests mock exactly one thing each:

| Function | Reads |
|---|---|
| `Get-LlmOsInfo` | `Win32_OperatingSystem`: Caption, BuildNumber, ProductType |
| `Get-LlmArch` | `PROCESSOR_ARCHITEW6432`, else `PROCESSOR_ARCHITECTURE` (`AMD64`→amd64, `ARM64`→arm64) |
| `Get-LlmCpuInfo` | `Win32_Processor` |
| `Get-LlmRamBytes` | `Win32_ComputerSystem.TotalPhysicalMemory` as **raw bytes**; `Get-LlmSystem` rounds to the nearest GiB, and the Pester mock returns bytes |
| `Get-LlmDimmSpeed` | highest `Win32_PhysicalMemory.ConfiguredClockSpeed`, else `Speed` (0 in VMs) |
| `Get-LlmDiskFreeGB` | `IO.DriveInfo` of the data root |
| `Get-LlmVideoControllers` | `Win32_VideoController`: Name, PNPDeviceID, ConfigManagerErrorCode |
| `Get-LlmRegistryVram` | the display class key `HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}\0000..`: `MatchingDeviceId`, `DriverDesc`, and bytes via `Get-LlmVramBytes` (QWORD `HardwareInformation.qwMemorySize`, else `MemorySize`; REG_BINARY handled) |
| `Get-LlmNvidiaSmi` | `nvidia-smi --query-gpu=name,memory.total --format=csv,noheader,nounits` rows |

**Never use `AdapterRAM`:** it is a 32-bit field capped at 4 GB. WMIC is removed in 24H2, so use `Get-CimInstance` only.

**Vendors.**
- The vendor comes from `PNPDeviceID`: `VEN_10DE` NVIDIA, `VEN_1002` AMD, `VEN_8086` Intel, anything else "other".
- A controller has no driver when its error code ≠ 0 or its name matches `Basic Display`.
- **NVIDIA:** from `nvidia-smi` when it works. A controller row is skipped only when `nvidia-smi` returned rows **and** that controller's driver is healthy. Any other NVIDIA controller becomes a `no-driver` row.
- **AMD:** VRAM comes from the registry key whose `MatchingDeviceId` prefixes the PNP ID, or whose `DriverDesc` equals the name. Under 2048 MiB means integrated.
- **Intel and other:** unsized.

**Pool and budgets.**
- The pool is the largest discrete NVIDIA or AMD card with runtime `ok`.
- With a pool: budget = VRAM × 0.75, no cap.
- Without: budget = RAM × 0.70; bandwidth = (MT/s, or 3200) × 8 × 2 ÷ 1000; cap = bandwidth × 0.65 ÷ 8.
- **Number formatting is invariant culture** throughout.
- Bandwidth label: "read from SMBIOS" or "assumed; DIMM speed unreadable".

**Pinned picks:** as on Ubuntu (20-ubuntu-spec §9), with the same numbers. Windows has only two runtime states, `ok` and `no-driver`, with no ROCm/Vulkan split. The AMD case shows "driver working", and there is no "AMD with no ROCm or Vulkan" case. The runtime texts:

| Vendor:state | Text |
|---|---|
| `nvidia:ok`, `amd:ok` | "driver working" |
| `nvidia:no-driver` | "NO DRIVER (nvidia-smi not working)" |
| `amd:no-driver` | "NO DRIVER" |
| Intel | "Vulkan only; VRAM not used for sizing" |
| Other | "not used by Ollama" |

<!-- SHARED:catalogue -->
### Model catalogue (shared contract, generation 3.4.0)

**Format.** One plain-text file. Pipe-delimited and hand-editable:
- `#` starts a comment.
- Blank lines are ignored.
- CRLF line endings are accepted on read.
- Files are written with LF.

Each data row is:

```
MIN_RAM_GB|TAG|SIZE_GB|ARCH|ROLE|VERIFIED|NOTES
```

| Column | Meaning |
|---|---|
| `MIN_RAM_GB` | Minimum **system** RAM (machine class). Compared with system RAM even when a GPU sizes the picks. |
| `TAG` | Exact Ollama tag, `name:tag`. Never invent one. |
| `SIZE_GB` | Download size of that exact tag. May be a decimal (`7.6`). |
| `ARCH` | `dense` or `moe`. |
| `ROLE` | `daily`, `reasoning`, `coding`, `vision` or `light`. |
| `VERIFIED` | `yes` only if the tag was confirmed in the Ollama registry; otherwise `no`. |
| `NOTES` | Free text, worded per platform. Never parsed. |

**Number handling.**
- Never feed a catalogue value to integer arithmetic.
- Compare sizes as decimals, culture-invariant: awk in bash, `[double]::Parse` with `InvariantCulture` in PowerShell.
- A row whose `MIN_RAM_GB` or `SIZE_GB` is not numeric (for example still `REVIEW`) is never picked.

**Header lines.**
- **`# Last-Updated: YYYY-MM-DD`** records when a *person* last reviewed the file.
  - Graded: under 90 days is recent; 90 to 180 is worth a look; over 180 is very likely stale.
  - `--recommend` and `--update` report the grade.
  - No tooling changes this line, except a confirmed `--refresh-catalog-apply`, which sets it to today.
- **`# Catalogue-Generation: X.Y.Z`** records which built-in catalogue the file descends from.
  - It is the MacOS-Local-LLM-Stack version in which the built-in rows last changed. That is currently **3.4.0**.
  - It is shared by all three repositories and bumped in all three together, only when the rows change.
  - A missing or older marker means "predates the built-in catalogue". `--recommend` notes it, and `--sync-models` offers a backed-up replacement.
  - Lineage is never judged from `Last-Updated`.

**Lifecycle.**
- The script writes the built-in catalogue on first use if none exists.
- It never overwrites an existing catalogue silently.
- What a read-only mode does when it cannot write differs per platform; each spec says which:
  - macOS: the catalogue is in the user's home, so it can always write.
  - Ubuntu: uses a temporary copy, deleted on exit.
  - Windows: uses the built-in text in memory.

**Selection.** Within each role, the **largest** entry that passes all three gates wins:
1. `SIZE_GB` ≤ the budget.
2. System RAM ≥ `MIN_RAM_GB`.
3. Dense entries only, and only when the platform defines a dense cap:
   - `SIZE_GB` ≤ dense cap.
   - Dense cap (GB) = bandwidth (GB/s) × 0.65 ÷ 8 tok/s.
   - Named constants: `DENSE_EFFICIENCY_PCT=65` (a percentage, divided by 100) and `DENSE_MIN_TPS=8`; on Windows, `$Script:DenseEfficiencyPct` and `$Script:DenseMinTps`.
   - MoE entries are exempt: only their active experts are read per token.

The bandwidth gate is the only MoE preference. Do not hard-prefer MoE: a dense model that passes may be better than any MoE that fits. Within a role, size tracks quality, so never list several quantizations of one model. Roles are shown in this order: daily, reasoning, coding, vision, light. The install pulls the daily pick, or the light pick when no daily pick fits.

**Built-in rows, generation 3.4.0.** These columns are identical on every platform; only NOTES differ.

| MIN_RAM_GB | TAG | SIZE_GB | ARCH | ROLE | VERIFIED |
|---|---|---|---|---|---|
| 4 | granite4.2:3b | 2.2 | dense | light | yes |
| 8 | qwen3.5:4b | 3.4 | dense | daily | yes |
| 16 | gemma4:12b | 7.6 | dense | daily | yes |
| 24 | gemma4:26b-a4b-it-qat | 16 | moe | daily | yes |
| 32 | qwen3.6:35b-a3b | 23 | moe | daily | yes |
| 8 | qwen3.5:4b | 3.4 | dense | reasoning | yes |
| 16 | gemma4:12b | 7.6 | dense | reasoning | yes |
| 24 | gemma4:26b-a4b-it-qat | 16 | moe | reasoning | yes |
| 32 | qwen3.8:27b | 18 | dense | reasoning | yes |
| 8 | qwen3.5:4b | 3.4 | dense | coding | yes |
| 16 | qwen3.5:9b | 6.6 | dense | coding | yes |
| 24 | devstral-small-2:24b | 15 | dense | coding | yes |
| 32 | qwen3.6:35b-a3b-coding | 23 | moe | coding | yes |
| 8 | qwen3.5:4b | 3.4 | dense | vision | yes |
| 16 | gemma4:12b | 7.6 | dense | vision | yes |
| 24 | gemma4:26b-a4b-it-qat | 16 | moe | vision | yes |
| 32 | qwen3.6:35b-a3b | 23 | moe | vision | yes |

The file groups these under comment headings: `# --- Light ...`, `# --- Daily drivers ...`, `# --- Reasoning ...`, `# --- Coding ...` and `# --- Vision ...`. Above them is a header that explains the format, the two header lines, the three gates, why architecture matters, and the VERIFIED column. All tags were verified live against the registry on 2026-09-30 and are re-checked by CI on every push.
<!-- /SHARED:catalogue -->

**NOTES.** These are identical to the Ubuntu rows; see 20-ubuntu-spec §9. The built-in catalogue text is a here-string. **Return it with CRLF converted to LF**: a CRLF checkout on Windows otherwise leaks `\r` into lines. Interpolate the generation and date.

## 11. Failure modes to pre-empt

1. 5.1 and non-ASCII source.
2. The `AdapterRAM` cap.
3. The secret must stay out of `sc qc` and the registry.
4. The Ollama tray app holds port 11434.
5. The Mark-of-the-Web.
6. `$ProgressPreference` must be SilentlyContinue around web calls.
7. TLS 1.2 on 5.1.
8. `curl.exe`, never `curl`.
9. A virtual account exists only after its service does.
10. Timeouts everywhere.
11. Parse decimals with invariant culture.
12. Native stderr under Stop is terminating on 5.1 (`Invoke-LlmNative`).
13. `$LASTEXITCODE` is unset under StrictMode until a native command has run.
14. Don't Join-Path onto a missing drive.

## 12. Documentation

The README covers:
- what it installs, requirements and the Quick start (elevated; `curl.exe -fLO`, `Unblock-File`);
- **the verification table**;
- **web search and signing in**;
- modes, options, sizing, GPUs, the catalogue, sync and benchmark;
- commands (with which need elevation), update, uninstall, file layout;
- ports and firewall (Private only, and how to widen it), security, troubleshooting, FAQ (why not OllamaSetup; why shawl), design notes, development and changelog.

## 13. Working style

<!-- SHARED:working-style -->
### Working style (shared)

- State assumptions and design decisions before writing code. Name the options, weigh the trade-offs and justify the choice.
- Push back on risk or unneeded complexity instead of complying silently.
- Verify current facts (package names, image tags, model tags, endpoints, versions) instead of relying on recall. Say which ones were verified and which were not. **Never invent model tags.**
- Say plainly what is and is not verified, in the README too. A path tested only against stubs is not verified on real hardware.
- Deliver complete files, never diffs.
- Lint and test before delivering.
- Comment *why*, not *what*, especially at each workaround.
- Every network call has a timeout. Readiness polls real endpoints instead of sleeping.
- Every prompt defaults to no. Deleting Open WebUI data (accounts and chats) takes two confirmations; every other removal takes one. `--yes` (or `-Yes`) answers only the install's own go-ahead, never a removal, an uninstall, a driver install or a third-party licence.
- Idempotent: re-running is safe and never overwrites user data or the secret key.
<!-- /SHARED:working-style -->

## 14. CI

**Lint** (`windows-latest`):
- Parse both files with `[System.Management.Automation.Language.Parser]::ParseFile` under **both** `powershell` (5.1) and `pwsh`.
- ASCII check on the script, the tests and `PSScriptAnalyzerSettings.psd1`, emitting an `::error file=..,line=..` per offending line.
- The header version equals `$ScriptVersion`.
- PSScriptAnalyzer 1.25.0, **one file per call**. `-Path` takes a single string, and an array fails the step.

**actionlint** (`ubuntu-24.04`, 1.7.7).

**Unit** (`windows-latest`, matrix shell `powershell`/`pwsh`):
- Install Pester **6.2.0**: `Install-PackageProvider NuGet` on 5.1, `-SkipPublisherCheck`. The runner's own Pester is older.
- A matrix value cannot be used as `shell:`, so use two steps with `if:`.
- Run with `New-PesterConfiguration` (`Run.PassThru`) and print one single-line `::error::` annotation per failed container and test, so causes show on the run page.

**Catalogue** (`ubuntu-24.04`):
- Extract the rows from the here-string.
- Live tag guard.
- A `continue-on-error` diff against the latest Linux release's rows.

**End to end** (matrix `windows-latest`, `windows-11-arm`; both required):
- Env: `LLMSTACK_ALLOW_SERVER=1`, `MODEL=smollm2:135m`, `GITHUB_TOKEN`.
- `shell: powershell` (5.1).

Steps:
1. Install with `-Yes -Model $env:MODEL -NoWebSearch`, teeing the log and annotating `ERROR` and `WARNING` lines on failure.
2. Each service is Running, Auto and under `NT SERVICE\<name>`.
3. 11434 listens on 127.0.0.1 only. Open WebUI answers. The model is listed.
4. The secret's ACL excludes Users, Authenticated Users and Everyone, and it is 64 hex characters.
5. The firewall rule is Private-only.
6. The service command line holds no secret and does hold `ENABLE_WEB_SEARCH=false`.
7. `llmstatus.cmd` shows two UPs.
8. A re-run keeps the secret.
8a. **Declining Docker Desktop** (skipped with a notice if `Docker Desktop.exe` exists): pipe `n` into a child `powershell.exe ... -File .\llmstack-windows.ps1 -Yes -Model $env:MODEL -SearxngPort 8888`. It exits 0 and prints `Web search is off.`; `config.json` has `SearxngMode` `off`; the Open WebUI service command line has `ENABLE_WEB_SEARCH=false` and no `SEARXNG_QUERY_URL`.
9. Restart the services.
10. `-Benchmark` prints a row.
11. Sync with piped `n` answers.
12. `-Update` (x64 only).
13. Uninstall with piped `y` answers, then check that no service, folder, firewall rule, PATH entry or listening port is left.
14. On failure, print the logs, with their last 4 lines as `::warning::` annotations.

Job timeouts: lint 10 min, unit 15, catalogue 5, end-to-end 75. The sync and uninstall steps pipe 20 `n` and 40 `y` answers into a child `powershell.exe -NoProfile -ExecutionPolicy Bypass -File` process.

**CI Pass** needs every job.

## 15. Pester layout (`tests/llmstack.Tests.ps1`)

**Setup.**
- **Root `BeforeAll`:**
  - Dot-source the script and save `$Script:Opt`.
  - Define the helpers:
    - `Set-Hw` (fake hardware table)
    - `New-Ctl`, `New-Vram`
    - `New-Data` (fresh data folder under `$TestDrive`, re-pointing every `$Script:` path)
    - `Get-Out` (captures stream 6 plus a `THROWN:` line with the `LLMSTACK: ` prefix stripped)
    - `Set-Answers` (a queue)
    - `Get-FakeId`
    - `Set-Catalog`
- **One outer `Describe`** wraps everything. **Pester allows `BeforeEach` only inside a block.** Its `BeforeEach`:
  - resets `$Script:Opt`, `$Script:Cfg` and the program paths;
  - creates new data;
  - mocks every probe from `$Script:Hw`, plus `Test-LlmAdmin` and `Read-LlmAnswer`;
  - mocks `Get-LlmHttpStatus` (a fake registry from `$Script:Live`, with `llama3.3:70b` always live), `Test-LlmRegistryReachable` and `Find-LlmNewFamilies`; registry manifest fetches go through a filtered `Invoke-LlmNative` mock for `curl.exe` that serves a list or a single manifest according to the Accept header, so the real fetch and its arguments are tested;
  - mocks `Invoke-LlmOllama` (list, show and rm, logging calls) and `Invoke-LlmNativeLive` (pulls).
- **The `Read-LlmAnswer` mock prints its prompt**, as the real one does, so tests can assert on the questions.
- **Pester 6 mocks do not fall through to the real command.** Never mock `Test-Path` with a filter; create real files instead. Never test a function that `BeforeEach` mocks; factor the logic into an unmocked helper, such as `Get-LlmVramBytes`.

**Describes:**
- **metadata and CLI:** ASCII, header version, mode exclusivity, validation, settings precedence, help;
- **hardware:** every case in Ubuntu §9, plus Windows 10 refused, Server gated by the env var, `de-DE` culture and the unsupported-OS install;
- **catalogue:** format, never overwritten, in-memory when not writable, no Last-Updated, CRLF, REVIEW rows, staleness;
- **sync:** all the shared-contract cases;
- **refresh:** the same cases as the other ports;
- **status;**
- **services and secrets:**
  - shawl and `sc.exe` arguments captured;
  - the secret is never in the env and is reused;
  - `-NoWebSearch`;
  - key randomness;
  - the `.cmd` files;
  - the compose file has no backslashes;
  - Docker Desktop is never installed without an explicit yes, even with `-Yes`;
  - declining Docker Desktop saves `off` and gives Open WebUI `ENABLE_WEB_SEARCH=false` and no SearXNG URL, and the message names `-SearxngPort`;
  - accepting keeps `local` and installs at the SearXNG step.
- `BeforeEach` also resets `$Script:InstallDockerDesktop` to `$false`.
- **1.0.1 additions:**
  - `-SearxngPort 0` and `-WebUIPort 65536` are rejected by `Invoke-LlmMain`, also with `-CheckModels`; an unbound port leaves the config value;
  - a non-admin `-SyncModels` with an old catalogue explains, does not ask, does not write, and still pulls;
  - `-Help` no longer says sync needs elevation;
  - `Invoke-LlmGuardedPull`: a normal exit code is returned without the message; an ordinary error is rethrown without it; a pipeline stop, run in a child PowerShell (the same edition as the test) that dot-sources the script and overrides `Invoke-LlmNativeLive` to throw `PipelineStoppedException`, prints the message and nothing after it. A real stop would end the Pester run, hence the child process.

- **1.0.2 additions:** a failed sync pull names its cause: a live tag says the download failed, gives the VPN/proxy hint and never says "Check the tag"; a missing tag says so and points at the library; an unreachable registry says so.

- **1.0.3 additions:** `Get-LlmPythonVersion` per architecture; `Test-LlmVenvMatches` against `pyvenv.cfg` files under `$TestDrive` (arm64 with an `aarch64` home: no; with an `x86_64` home: yes; amd64: yes; no `pyvenv.cfg`: no); `Initialize-LlmVenv` rebuilds a mismatched venv and leaves a matching one alone (uv mocked).
- **1.1.0 additions:**
  - `Get-LlmSavedBytes` against real files under `$TestDrive`: finished blobs plus part `Completed` values; the main `-partial` file is not counted; a part file with no `Completed` gives `$null`; a missing folder gives `$null`; an empty folder gives 0.
  - `Format-LlmBytes` under `de-DE`: `3.5 GB` and `350 MB`.
  - `Invoke-LlmResumingPull` with `$Script:ResumePauseS = 0` (set in `BeforeEach`), mocking `Invoke-LlmNativeLive` and `Get-LlmSavedBytes` with queued results, and the registry through the existing `Get-LlmHttpStatus` mock: progress twice then success (three pulls, returns 0); no progress (three pulls, the give-up line); growth resets the count (six pulls); unknown progress (ten pulls, "Attempt 9 of 10"); a 404 (one pull, no "Attempt" line); progress that turns unknown at attempt 11 (stops at once, "after 11 attempts"); and `Invoke-LlmSync` resuming a pick, listing it under Pulled and going on to the removals.
  - `LLMSTACK_RESUME_PAUSE="5`n"` is ignored (a child PowerShell prints a pause of 10).
  - A pipeline stop during the pause, run in a child PowerShell that overrides `Start-Sleep` to throw `PipelineStoppedException`, prints the interrupted message.

- **1.2.0 additions:** `Install-LlmWebUIPackages` passes `open-webui!=0.13.5` to uv; the refresh cases of macOS 3.8.0, with the HTTP layer mocked (`Get-LlmHttpStatus` for probes; a page and manifest fetcher for tags pages, `library?sort=newest` and manifest bodies): tags page candidates, the build-tag filter, the `-q4_K_M` fallback, aliases by manifest ID, SIZE under `de-DE` (`22.7`, never `22,7`), ARCH, the size-probe fallback, `-Discover` without `:latest` and its limit, aliases of kept and pending suggestions on a second refresh, a latest-only page, and the pending-suggestions report in `-Recommend` and `-SyncModels`.

- **1.5.2 additions:** the macOS 3.11.2 cases for manifest lists in `-SyncModels`.
- **1.5.1 additions:** the macOS 3.11.1 cases for the report when no pending tag fits.
- **1.5.0 additions:** the macOS 3.11.0 cases for `-AdoptFitting` and the pick changes.
- **1.4.0 additions:** the refresh cases of macOS 3.10.0 (re-vetting of generated rows and pending lines, the wider build filter, hosted tags, model keys, the coding rule, `-Adopt` including its all-or-nothing refusal, the empty-diff apply, and the report's dense cap and hint), with pages through the `Get-LlmWebPage` mock and answers through the `Read-LlmAnswer` mock.
- **1.3.0 additions:** the refresh cases of macOS 3.9.0 (filled fields, the MIN_RAM rule against the built-in rows, `-AcceptNew`), with the family and tag pages served through the `Get-LlmWebPage` mock.

Total: 94 tests (91 in 1.2.0, 83 in 1.1.0, 71 in 1.0.3, 66 in 1.0.2, 63 in 1.0.1, 54 in 1.0.0).

## Appendix — Version history

| Version | Change |
|---|---|
| 1.5.2 (2026-12-14) | `-SyncModels` understands manifest lists: a build pulled as any entry of the list counts as current |
| 1.5.1 (2026-12-14) | When no pending suggestion fits this machine, the report says so and why, and no longer suggests `-Adopt` |
| 1.5.0 (2026-12-14) | `-AdoptFitting` adopts every pending suggestion that could be picked on this machine in one confirmed step; `-Adopt` and `-AdoptFitting` print which picks changed; the pending report mentions `-AdoptFitting` |
| 1.4.0 (2026-12-14) | Refresh drops hosted (`cloud`) tags and more build tags (`int*`, `iq*`, `qat`, `f16`…), skips other builds of a model already present, gives `-code`/`-coding` models only the coding role, and re-vets generated rows and pending suggestions, commenting out the ones the rules now reject; `-Adopt <tag>` makes named suggestions live (the way a `-Discover` find becomes a pick); the pending report's hint is accurate and its "Would fit" applies the dense cap; an apply with nothing to change only offers to mark the catalogue reviewed (deepthought, 2026-12-14) |
| 1.3.0 (2026-11-28) | Suggestions arrive complete (MIN_RAM, ARCH, ROLE and NOTES filled in by the program); `-AcceptNew` adds new models from the catalogue's own families as live rows in one confirmed apply |
| 1.2.0 (2026-11-28) | Open WebUI 0.13.5 is excluded, because it crashes at startup on Windows (`dir='/tmp'`); `-RefreshCatalog` reads each family's real tags from its ollama.com tags page (one candidate per model, aliases skipped, SIZE and ARCH filled in); `-Discover` scans the newest 60 families and no longer needs `:latest`; `-Recommend` and `-SyncModels` report pending `# REVIEW:` suggestions |
| 1.1.0 (2026-10-19) | `-SyncModels` resumes a cut-off pull by itself while Ollama's saved progress grows; it stops after 3 attempts in a row with none, or after 10 when progress can't be read |
| 1.0.3 (2026-10-19) | Windows 11 ARM64: Open WebUI runs in an x64 Python under emulation, because no Open WebUI release resolves on `win_arm64` any more; an existing native-ARM64 venv is rebuilt on install or `-Update` |
| 1.0.2 (2026-10-08) | `-SyncModels` says why each pull failed (live tag: download cut off; missing tag; registry unreachable) instead of always suggesting the tag |
| 1.0.1 (2026-10-01) | Ctrl-C during pulls prints the interrupted message (backlog 4b); declining Docker Desktop turns web search off before Open WebUI is configured (4c); ports validated when given, in every mode (4d); `-SyncModels` needs no elevation and explains instead of failing when a catalogue replacement would need it (4e); `PROMPT.md` exported from this spec |
| 1.0.0 (2026-09-30) | First version; PR #1 merged as `ef5b4b3`. CI fixes before merge: root `BeforeEach`; analyzer per file; failures as annotations; arm64 job made required; LF-only built-in catalogue; `Get-LlmVramBytes`; the prompt mock prints its question |
