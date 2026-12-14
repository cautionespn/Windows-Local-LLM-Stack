# Pester 6 unit tests for llmstack-windows.ps1. No network, no admin, no
# services: every hardware probe, native command, prompt and registry call
# is mocked, and each test gets its own data folder under $TestDrive.
#
#   Invoke-Pester -Path tests -Output Detailed
#
# Runs on Windows PowerShell 5.1 and PowerShell 7. Keep this file ASCII.

BeforeAll {
  . (Join-Path (Split-Path -Parent $PSScriptRoot) 'llmstack-windows.ps1')
  $Script:OptDefault = $Script:Opt.Clone()
  $Script:PathDefault = @{ ProgramRoot = $Script:ProgramRoot; BinDir = $Script:BinDir; InstalledScript = $Script:InstalledScript; ProgramFilesDir = $Script:ProgramFilesDir }

  # Fake hardware read by the probe mocks below.
  function Set-Hw {
    param([int]$RamGB = 64, [int]$Mts = 0, [string[]]$Smi = @(), [object[]]$Ctl = @(), [object[]]$Vram = @(),
          [int]$Build = 26100, [int]$Product = 1, [string]$Arch = 'amd64', [int]$DiskGB = 500)
    $Script:Hw = @{ RamGB = $RamGB; Mts = $Mts; Smi = $Smi; Ctl = $Ctl; Vram = $Vram; Build = $Build; Product = $Product; Arch = $Arch; DiskGB = $DiskGB }
  }
  function New-Ctl([string]$Name, [string]$Ven, [int]$ErrorCode = 0) {
    [pscustomobject]@{ Name = $Name; PNPDeviceID = "PCI\VEN_$Ven&DEV_1234&SUBSYS_00000000&REV_00\4&0&0&0008"; ErrorCode = $ErrorCode }
  }
  function New-Vram([string]$Ven, [double]$MiB, [string]$Desc = '') {
    [pscustomobject]@{ MatchingDeviceId = "pci\ven_$($Ven.ToLower())&dev_1234"; DriverDesc = $Desc; Bytes = $MiB * 1MB }
  }
  # A fresh data folder; every path under it follows.
  function New-Data {
    $Script:DataRoot = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $Script:DataRoot | Out-Null
    $Script:ConfigFile = Join-Path $Script:DataRoot 'config.json'
    $Script:CatalogPath = Join-Path $Script:DataRoot 'models.catalog'
    $Script:WebUIDataDir = Join-Path $Script:DataRoot 'open-webui'
    $Script:SecretFile = Join-Path $Script:WebUIDataDir '.webui_secret_key'
    $Script:LogDir = Join-Path $Script:DataRoot 'logs'
    $Script:ModelsDir = Join-Path $Script:DataRoot 'ollama\models'
    $Script:SearxngDir = Join-Path $Script:DataRoot 'searxng'
    $Script:SearxngSettings = Join-Path $Script:SearxngDir 'settings.yml'
    $Script:ComposeFile = Join-Path $Script:DataRoot 'compose.yaml'
    $Script:VenvDir = Join-Path $Script:DataRoot 'venv'
    $Script:CatalogInMemory = $false
    $Script:ProposalBuilt = $false
  }
  # Everything the block writes to the console (stream 6), plus a THROWN:
  # line when it stops with an error, as one string.
  function Get-Out([scriptblock]$Sb) {
    & { try { & $Sb } catch { Write-Host "THROWN: $(($_.Exception.Message) -replace '^LLMSTACK: ', '')" } } 6>&1 | Out-String -Width 400
  }
  function Set-Answers([string[]]$A) {
    $Script:Answers = New-Object System.Collections.Generic.Queue[string]
    foreach ($x in $A) { $Script:Answers.Enqueue($x) }
  }
  # ID `ollama list` shows for a build: first 12 hex of SHA-256 of its manifest.
  # The fake registry serves "manifest:<tag>:v1"; stale builds used ":old".
  function Get-FakeDigest([string]$Tag, [string]$Rev = 'v1') {
    $sha = [Security.Cryptography.SHA256]::Create()
    ($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes("manifest:${Tag}:$Rev")) | ForEach-Object { $_.ToString('x2') }) -join ''
  }
  function Get-FakeId([string]$Tag, [string]$Rev = 'v1') { (Get-FakeDigest $Tag $Rev).Substring(0, 12) }
  function Set-Catalog([string[]]$Lines) { [IO.File]::WriteAllText($Script:CatalogPath, (($Lines -join "`n") + "`n")) }
}

# Pester allows BeforeEach only inside a block, so one Describe wraps them all.
Describe 'llmstack-windows.ps1' {

BeforeEach {
  $Script:Opt = $Script:OptDefault.Clone()
  $Script:Cfg = [ordered]@{ WebUIPort = 8080; SearxngMode = 'local'; SearxngUrl = 'http://127.0.0.1:8888'; SearxngPort = 8888 }
  foreach ($k in $Script:PathDefault.Keys) { Set-Variable -Name $k -Scope Script -Value $Script:PathDefault[$k] }
  $Script:AssumeYes = $false
  $Script:InstallDockerDesktop = $false
  New-Data
  Set-Hw
  Set-Answers @()
  $Script:Ollama = @{ Models = @(); Stale = @(); Mlx = @(); PullFail = @(); Down = $false; Embed = @(); Calls = (New-Object System.Collections.Generic.List[string]) }
  $Script:Live = @()      # tags the fake registry serves; '*' means all
  $Script:RegDown = $false
  $Script:Lists = @()     # tags the fake registry serves as a manifest list (gguf + mlx)
  $Script:EmptyLists = @()  # tags served as a manifest list with no entries
  $Script:CurlAccepts = New-Object System.Collections.Generic.List[string]
  $Script:ResumePauseS = 0  # resuming a cut-off pull never waits in tests

  Mock Get-LlmOsInfo { [pscustomobject]@{ Caption = 'Microsoft Windows 11 Pro'; Build = $Script:Hw.Build; ProductType = $Script:Hw.Product } }
  Mock Get-LlmArch { $Script:Hw.Arch }
  Mock Get-LlmCpuInfo { [pscustomobject]@{ Name = 'Test CPU 9000'; Threads = 16 } }
  Mock Get-LlmRamBytes { [double]$Script:Hw.RamGB * 1GB - 250MB }
  Mock Get-LlmDimmSpeed { $Script:Hw.Mts }
  Mock Get-LlmDiskFreeGB { $Script:Hw.DiskGB }
  Mock Get-LlmVideoControllers { $Script:Hw.Ctl }
  Mock Get-LlmRegistryVram { $Script:Hw.Vram }
  Mock Get-LlmNvidiaSmi { $Script:Hw.Smi }
  Mock Test-LlmAdmin { $true }
  # The real prompt prints its question; the mock does too, so tests can see it.
  Mock Read-LlmAnswer { param([string]$Prompt) Write-Host "$Prompt [y/N]:"; if ($Script:Answers.Count -gt 0) { $Script:Answers.Dequeue() } else { '' } }

  Mock Get-LlmHttpStatus {
    param([string]$Url)
    if ($Script:RegDown) { return '000' }
    if ($Url -match '/v2/library/([^/]+)/manifests/(.+)$') {
      $tag = "$($Matches[1]):$($Matches[2])"
      if ($Script:Live -contains '*' -or $Script:Live -contains $tag -or $tag -eq 'llama3.3:70b') { return '200' }
      return '404'
    }
    return '000'
  }
  Mock Test-LlmRegistryReachable { -not $Script:RegDown }
  # Registry manifest fetches by curl.exe, so the real fetch and its Accept
  # header are exercised: a manifest list for tags in $Script:Lists (entries
  # "manifest:<tag>:v1" gguf and ":mlx"), an empty list for $Script:EmptyLists,
  # when Ollama's list type is accepted; otherwise "manifest:<tag>:v1".
  Mock Invoke-LlmNative -ParameterFilter { $Exe -eq 'curl.exe' -and (($Arguments -join ' ') -match '/v2/library/[^/]+/manifests/') } {
    param([string]$Exe, [string[]]$Arguments)
    if ($Script:RegDown) { return [pscustomobject]@{ Code = 7; Output = @() } }
    $a = @($Arguments); $acc = ''; $path = ''; $url = ''
    for ($k = 0; $k -lt $a.Count; $k++) {
      if ($a[$k] -eq '-H' -and $k + 1 -lt $a.Count) { $acc = $a[$k + 1] }
      if ($a[$k] -eq '-o' -and $k + 1 -lt $a.Count) { $path = $a[$k + 1] }
      if ($a[$k] -like 'http*') { $url = $a[$k] }
    }
    $Script:CurlAccepts.Add($acc)
    $null = $url -match '/v2/library/([^/]+)/manifests/(.+)$'
    $tag = "$($Matches[1]):$($Matches[2])"
    $list = $acc -cmatch 'manifest\.list'
    if ($list -and $Script:Lists -ccontains $tag) {
      $d = '"mediaType":"application/vnd.docker.distribution.manifest.v2+json","digest":"sha256:'
      $body = '{"schemaVersion":2,"mediaType":"application/vnd.ollama.manifest.list.v2+json","manifests":[{' + $d + (Get-FakeDigest $tag 'v1') + '","runner":"llamacpp","format":"gguf"},{' + $d + (Get-FakeDigest $tag 'mlx') + '","runner":"mlx","format":"safetensors"}]}'
    } elseif ($list -and $Script:EmptyLists -ccontains $tag) {
      $body = '{"schemaVersion":2,"mediaType":"application/vnd.ollama.manifest.list.v2+json","manifests":[]}'
    } else { $body = "manifest:${tag}:v1" }
    if ($path) { [IO.File]::WriteAllText($path, $body) }
    return [pscustomobject]@{ Code = 0; Output = @() }
  }
  # ollama.com pages by URL; tag -> tag whose manifest it serves; tag -> bytes.
  $Script:Pages = @{}
  $Script:Alias = @{}
  $Script:Sizes = @{}
  Mock Get-LlmWebPage { param([string]$Url) if ($Script:Pages.ContainsKey($Url)) { $Script:Pages[$Url] } else { '' } }
  Mock Get-LlmManifest {
    param([string]$Tag)
    if ($Script:RegDown) { return [pscustomobject]@{ Code = '000'; Id = ''; Bytes = [long]-1 } }
    if (-not ($Script:Live -contains '*' -or $Script:Live -contains $Tag -or $Tag -eq 'llama3.3:70b')) { return [pscustomobject]@{ Code = '404'; Id = ''; Bytes = [long]-1 } }
    $canon = $Tag; if ($Script:Alias.ContainsKey($Tag)) { $canon = $Script:Alias[$Tag] }
    $bytes = [long]1000000500; if ($Script:Sizes.ContainsKey($canon)) { $bytes = [long]$Script:Sizes[$canon] }
    [pscustomobject]@{ Code = '200'; Id = (Get-FakeId $canon); Bytes = $bytes }
  }

  Mock Invoke-LlmOllama {
    param([string[]]$Arguments)
    $Script:Ollama.Calls.Add(($Arguments -join ' '))
    switch ($Arguments[0]) {
      'list' {
        if ($Script:Ollama.Down) { return [pscustomobject]@{ Code = 1; Output = @('Error: could not connect to ollama') } }
        $o = @('NAME                      ID              SIZE      MODIFIED')
        foreach ($m in $Script:Ollama.Models) {
          $n = ConvertTo-LlmModelName $m
          $rev = 'v1'; if ($Script:Ollama.Mlx -contains $n) { $rev = 'mlx' }
          if ($Script:Ollama.Stale -contains $n) { $rev = 'old' }
          $o += "$m    $(Get-FakeId $n $rev)    4.1 GB    2 weeks ago"
        }
        return [pscustomobject]@{ Code = 0; Output = $o }
      }
      'show' {
        if ($Script:Ollama.Embed -contains $Arguments[1]) { return [pscustomobject]@{ Code = 0; Output = @('  Capabilities', '    embedding', '') } }
        return [pscustomobject]@{ Code = 0; Output = @('  Capabilities', '    completion', '') }
      }
      default { return [pscustomobject]@{ Code = 0; Output = @() } }
    }
  }
  # Pulls go through the live runner so their progress shows.
  Mock Invoke-LlmNativeLive {
    param([string[]]$Arguments)
    $Script:Ollama.Calls.Add(($Arguments -join ' '))
    if ($Arguments[0] -eq 'pull' -and $Script:Ollama.PullFail -contains $Arguments[1]) { return 1 }
    return 0
  }
}

# ===========================================================================
Describe 'Script metadata and CLI validation' {
  It 'is ASCII only (Windows PowerShell 5.1 reads BOM-less scripts as ANSI)' {
    $bytes = [IO.File]::ReadAllBytes((Join-Path (Split-Path -Parent $PSScriptRoot) 'llmstack-windows.ps1'))
    @($bytes | Where-Object { $_ -gt 127 }).Count | Should -Be 0
  }
  It 'has a header version that matches $ScriptVersion' {
    $text = [IO.File]::ReadAllText((Join-Path (Split-Path -Parent $PSScriptRoot) 'llmstack-windows.ps1'))
    $text | Should -Match ([regex]::Escape("llmstack-windows.ps1  v$($Script:ScriptVersion)"))
  }
  It 'refuses two modes at once' {
    $Script:Opt.Recommend = $true; $Script:Opt.Status = $true
    { Invoke-LlmMain } | Should -Throw -ExpectedMessage '*Choose one mode*'
  }
  It 'validates -OllamaVersion' {
    $Script:Opt.OllamaVersion = 'latest'; $Script:Opt.Version = $true
    { Invoke-LlmMain } | Should -Throw -ExpectedMessage '*must look like 0.35.0*'
  }
  It 'validates -Model' {
    $Script:Opt.Model = 'bad tag!'; $Script:Opt.Version = $true
    { Invoke-LlmMain } | Should -Throw -ExpectedMessage '*must be an Ollama tag*'
  }
  It 'refuses -SearxngUrl with -NoWebSearch' {
    $Script:Opt.SearxngUrl = 'http://x:8888'; $Script:Opt.NoWebSearch = $true; $Script:Opt.Version = $true
    { Invoke-LlmMain } | Should -Throw -ExpectedMessage '*not both*'
  }
  It 'rejects ports out of range' {
    $Script:Opt.WebUIPort = 70000
    { Resolve-LlmSettings } | Should -Throw -ExpectedMessage '*Invalid port*'
  }
  It 'treats an unbound port as not given' {
    $Script:OptDefault.WebUIPort | Should -BeNullOrEmpty
    $Script:OptDefault.SearxngPort | Should -BeNullOrEmpty
    [IO.File]::WriteAllText($Script:ConfigFile, '{ "WebUIPort": 3000, "SearxngMode": "local", "SearxngUrl": "", "SearxngPort": 8899 }')
    Resolve-LlmSettings
    $Script:Cfg.WebUIPort | Should -Be 3000
    $Script:Cfg.SearxngPort | Should -Be 8899
  }
  It 'rejects -SearxngPort 0 and -WebUIPort 65536 in every mode, before dispatching' {
    $Script:Opt.SearxngPort = 0; $Script:Opt.CheckModels = $true
    { Invoke-LlmMain } | Should -Throw -ExpectedMessage '*Invalid port for -SearxngPort*'
    $Script:Opt = $Script:OptDefault.Clone()
    $Script:Opt.WebUIPort = 65536; $Script:Opt.Version = $true
    { Invoke-LlmMain } | Should -Throw -ExpectedMessage '*Invalid port for -WebUIPort*'
  }
  It 'rejects a SearXNG URL without a scheme' {
    $Script:Opt.SearxngUrl = '192.168.1.2:8888'
    { Resolve-LlmSettings } | Should -Throw -ExpectedMessage '*must start with http*'
  }
  It 'resolves settings: config first, then parameters' {
    [IO.File]::WriteAllText($Script:ConfigFile, '{ "WebUIPort": 3000, "SearxngMode": "remote", "SearxngUrl": "http://10.0.0.5:8899", "SearxngPort": 8888 }')
    Resolve-LlmSettings
    $Script:Cfg.WebUIPort | Should -Be 3000
    $Script:Cfg.SearxngMode | Should -Be 'remote'
    $Script:Opt.NoWebSearch = $true
    Resolve-LlmSettings
    $Script:Cfg.SearxngMode | Should -Be 'off'
  }
  It 'says -SyncModels needs elevation only to replace a catalogue' {
    $out = Get-Out { Show-LlmHelp }
    $out | Should -Match 'needs one only to replace an outdated catalogue'
    $out | Should -Not -Match 'uninstall and sync need'
  }
  It 'prints help naming every mode and option' {
    $out = Get-Out { Show-LlmHelp }
    foreach ($m in @('-Install', '-Update', '-Status', '-Recommend', '-SyncModels', '-Benchmark', '-Uninstall', '-CheckModels',
                     '-RefreshCatalog', '-RefreshCatalogApply', '-SearxngUrl', '-NoWebSearch', '-WebUIPort', '-Model', '-NoModel',
                     '-OllamaVersion', '-Yes', '-Discover')) {
      $out | Should -Match ([regex]::Escape($m))
    }
  }
}

# ===========================================================================
Describe 'Hardware detection and picks' {
  It 'CPU 16 GB DDR5-5600: bandwidth from SMBIOS, dense cap applied' {
    Set-Hw -RamGB 16 -Mts 5600
    $out = Get-Out { Show-LlmRecommendations }
    $out | Should -Match 'System RAM: +16 GB'
    $out | Should -Match 'RAM bandwidth: +~90 GB/s \(DDR 5600 MT/s, read from SMBIOS'
    $out | Should -Match 'Dense model cap: +~7\.3 GB'
    $out | Should -Match 'CPU and RAM: 70% of 16 GB = ~11\.2 GB'
    $out | Should -Match 'daily: +qwen3\.5:4b'
    $out | Should -Match 'coding: +qwen3\.5:9b'
    $out | Should -Not -Match 'gemma4:12b'
    $out | Should -Match 'GPUs: +none found'
  }
  It 'CPU 64 GB with unreadable DIMM speed assumes DDR4-3200' {
    $out = Get-Out { Show-LlmRecommendations }
    $out | Should -Match 'DDR 3200 MT/s, assumed'
    $out | Should -Match '~51 GB/s'
    $out | Should -Match 'Dense model cap: +~4\.1 GB'
    $out | Should -Match 'daily: +qwen3\.6:35b-a3b\s'
    $out | Should -Match 'reasoning: +gemma4:26b-a4b-it-qat'
    $out | Should -Match 'coding: +qwen3\.6:35b-a3b-coding'
    $out | Should -Not -Match 'qwen3\.8:27b'
  }
  It '7 GB VM gets only the light pick' {
    Set-Hw -RamGB 7
    $out = Get-Out { Show-LlmRecommendations }
    $out | Should -Match 'light: +granite4\.2:3b'
    $out | Should -Not -Match 'daily:'
  }
  It 'NVIDIA 24 GB sizes from VRAM with no dense cap, listed once' {
    Set-Hw -RamGB 64 -Smi @('NVIDIA GeForce RTX 4090, 24564') -Ctl @((New-Ctl 'NVIDIA GeForce RTX 4090' '10DE'))
    $out = Get-Out { Show-LlmRecommendations }
    $out | Should -Match 'NVIDIA GeForce RTX 4090 +\[discrete, 24\.0 GB\] +driver working'
    $out | Should -Match 'GPU NVIDIA GeForce RTX 4090: 75% of 24 GB VRAM = ~18\.0 GB'
    $out | Should -Match 'No dense-speed cap'
    $out | Should -Match 'daily: +gemma4:26b-a4b-it-qat'
    $out | Should -Match 'reasoning: +qwen3\.8:27b'
    $out | Should -Match 'coding: +devstral-small-2:24b'
    ([regex]::Matches($out, 'RTX 4090 +\[')).Count | Should -Be 1
  }
  It 'NVIDIA without a driver (Basic Display Adapter) sizes as CPU' {
    Set-Hw -RamGB 32 -Mts 4800 -Ctl @((New-Ctl 'Microsoft Basic Display Adapter' '10DE'))
    $out = Get-Out { Show-LlmRecommendations }
    $out | Should -Match 'NO DRIVER'
    $out | Should -Match 'nvidia\.com/drivers'
    $out | Should -Match 'Sizing: +CPU and RAM'
  }
  It 'AMD 16 GB sizes from the registry VRAM (not the 4 GB AdapterRAM cap)' {
    Set-Hw -RamGB 32 -Ctl @((New-Ctl 'AMD Radeon RX 7800 XT' '1002')) -Vram @((New-Vram '1002' 16368))
    $out = Get-Out { Show-LlmRecommendations }
    $out | Should -Match 'AMD Radeon RX 7800 XT +\[discrete, 16\.0 GB\] +driver working'
    $out | Should -Match 'GPU AMD Radeon RX 7800 XT: 75% of 16 GB VRAM = ~12\.0 GB'
    $out | Should -Match 'daily: +gemma4:12b'
    $out | Should -Match 'coding: +qwen3\.5:9b'
  }
  It 'reads VRAM stored as QWORD, REG_BINARY or DWORD' {
    Get-LlmVramBytes ([pscustomobject]@{ 'HardwareInformation.qwMemorySize' = [UInt64](16GB) }) | Should -Be ([double]16GB)
    Get-LlmVramBytes ([pscustomobject]@{ 'HardwareInformation.qwMemorySize' = [BitConverter]::GetBytes([UInt64](8GB)) }) | Should -Be ([double]8GB)
    Get-LlmVramBytes ([pscustomobject]@{ 'HardwareInformation.MemorySize' = [BitConverter]::GetBytes([UInt32](2GB)) }) | Should -Be ([double]2GB)
    Get-LlmVramBytes ([pscustomobject]@{ DriverDesc = 'no size' }) | Should -Be 0
  }
  It 'AMD APU (512 MB carve-out) is integrated and sizes as CPU' {
    Set-Hw -RamGB 32 -Ctl @((New-Ctl 'AMD Radeon(TM) Graphics' '1002')) -Vram @((New-Vram '1002' 512))
    $out = Get-Out { Show-LlmRecommendations }
    $out | Should -Match '\[integrated, 0\.5 GB\]'
    $out | Should -Match 'Sizing: +CPU and RAM'
  }
  It 'Intel GPUs are listed but never size the picks' {
    Set-Hw -RamGB 32 -Ctl @((New-Ctl 'Intel(R) Arc(TM) A770 Graphics' '8086'))
    $out = Get-Out { Show-LlmRecommendations }
    $out | Should -Match 'Arc\(TM\) A770 Graphics +\[unsized, VRAM unknown\]'
    $out | Should -Match 'OLLAMA_IGPU_ENABLE=1'
    $out | Should -Match 'Sizing: +CPU and RAM'
  }
  It 'NVIDIA 12 GB + AMD 24 GB: the larger card sizes' {
    Set-Hw -RamGB 64 -Smi @('NVIDIA GeForce RTX 3060, 12288') -Ctl @((New-Ctl 'NVIDIA GeForce RTX 3060' '10DE'), (New-Ctl 'AMD Radeon RX 7900 XTX' '1002')) -Vram @((New-Vram '1002' 24560))
    $out = Get-Out { Show-LlmRecommendations }
    $out | Should -Match 'GPU AMD Radeon RX 7900 XTX: 75% of 24 GB'
    $out | Should -Match 'RTX 3060 +\[discrete, 12\.0 GB\]'
  }
  It 'Windows 10 is unsupported' {
    Set-Hw -Build 19045
    (Test-LlmOsSupported (Get-LlmSystem)) | Should -BeFalse
    Get-Out { Show-LlmRecommendations } | Should -Match 'unsupported: this script targets Windows 11'
  }
  It 'Windows Server is unsupported unless LLMSTACK_ALLOW_SERVER=1' {
    Set-Hw -Product 3
    $saved = $env:LLMSTACK_ALLOW_SERVER
    try {
      $env:LLMSTACK_ALLOW_SERVER = ''
      (Test-LlmOsSupported (Get-LlmSystem)) | Should -BeFalse
      $env:LLMSTACK_ALLOW_SERVER = '1'
      (Test-LlmOsSupported (Get-LlmSystem)) | Should -BeTrue
    } finally { $env:LLMSTACK_ALLOW_SERVER = $saved }
  }
  It 'parses decimal sizes the same in a comma-decimal culture' {
    $saved = [Threading.Thread]::CurrentThread.CurrentCulture
    try {
      [Threading.Thread]::CurrentThread.CurrentCulture = [Globalization.CultureInfo]::GetCultureInfo('de-DE')
      ConvertTo-LlmDouble '7.6' | Should -Be 7.6
      Set-Hw -RamGB 16 -Mts 5600
      Get-Out { Show-LlmRecommendations } | Should -Match 'Dense model cap: +~7\.3 GB'
    } finally { [Threading.Thread]::CurrentThread.CurrentCulture = $saved }
  }
  It 'the install refuses an unsupported OS before changing anything' {
    Set-Hw -Build 19045
    Mock Confirm-LlmInstall { $true }
    $out = Get-Out { Invoke-LlmInstall }
    $out | Should -Match 'THROWN: .*supports Windows 11'
    Should -Invoke Confirm-LlmInstall -Times 0
  }
}

# ===========================================================================
Describe 'Model catalogue' {
  It 'ships a well-formed catalogue' {
    $lines = @((Get-LlmDefaultCatalogText).Split("`n"))
    ($lines -match '^# Last-Updated: \d{4}-\d{2}-\d{2}$').Count | Should -Be 1
    ($lines -match "^# Catalogue-Generation: $([regex]::Escape($Script:CatalogGeneration))$").Count | Should -Be 1
    $rows = @($lines | Where-Object { $_ -and $_ -notmatch '^#' })
    $rows.Count | Should -BeGreaterThan 10
    foreach ($r in $rows) {
      $f = $r.Split('|')
      $f.Count | Should -Be 7
      $f[1] | Should -Match '^[a-z0-9][a-z0-9._-]*(/[a-z0-9._-]+)?:[a-z0-9._-]+$'
      $f[3] | Should -BeIn @('moe', 'dense')
      $f[4] | Should -BeIn @('daily', 'reasoning', 'coding', 'vision', 'light')
      $f[5] | Should -BeIn @('yes', 'no')
    }
    @($rows | Where-Object { $_.Split('|')[4] -eq 'daily' -and $_.Split('|')[5] -eq 'yes' }).Count | Should -BeGreaterThan 0
  }
  It 'writes the catalogue once and never overwrites it' {
    [void](Get-Out { Show-LlmRecommendations })
    Test-Path $Script:CatalogPath | Should -BeTrue
    Add-Content -Path $Script:CatalogPath -Value '# my edit'
    [void](Get-Out { Show-LlmRecommendations })
    (Get-Content $Script:CatalogPath) -contains '# my edit' | Should -BeTrue
  }
  It 'uses the built-in catalogue in memory when it cannot write' {
    Mock Test-LlmAdmin { $false }
    Remove-Item $Script:DataRoot -Recurse -Force
    $out = Get-Out { Show-LlmRecommendations }
    $out | Should -Match 'using the built-in one'
    $out | Should -Match 'daily: +qwen3\.6:35b-a3b\s'
    Test-Path $Script:CatalogPath | Should -BeFalse
  }
  It 'handles a catalogue with no Last-Updated line' {
    Set-Catalog @('32|qwen3.6:35b-a3b|24|moe|daily|yes|x')
    $out = Get-Out { Show-LlmRecommendations }
    $out | Should -Match 'daily: +qwen3\.6:35b-a3b'
    $out | Should -Match "no readable 'Last-Updated"
    $out | Should -Match 'predates the generation'
  }
  It 'reads CRLF catalogues' {
    [IO.File]::WriteAllText($Script:CatalogPath, "# Last-Updated: 2026-09-30`r`n# Catalogue-Generation: 3.4.0`r`n32|qwen3.6:35b-a3b|24|moe|daily|yes|x`r`n")
    $out = Get-Out { Show-LlmRecommendations }
    $out | Should -Match 'daily: +qwen3\.6:35b-a3b'
    $out | Should -Not -Match 'predates'
  }
  It 'never picks an unreviewed REVIEW row' {
    Set-Catalog @('# Last-Updated: 2026-09-30', 'REVIEW|big:99b|REVIEW|moe|daily|yes|x', '8|small:1b|1|dense|daily|yes|y')
    Get-Out { Show-LlmRecommendations } | Should -Match 'daily: +small:1b'
  }
  It 'grades staleness from Last-Updated' {
    Set-Catalog @("# Last-Updated: $((Get-Date).AddDays(-200).ToString('yyyy-MM-dd'))", '8|small:1b|1|dense|daily|yes|y')
    Get-Out { Show-LlmCatalogAge } | Should -Match 'very likely stale'
  }
}

# ===========================================================================
Describe 'Sync models' {
  # Picks on the default 64 GB CPU machine: qwen3.6:35b-a3b (daily, vision),
  # gemma4:26b-a4b-it-qat (reasoning), qwen3.6:35b-a3b-coding (coding),
  # granite4.2:3b (light).
  It 'pulls only chosen picks and removes only models answered yes, pulls first' {
    $Script:Ollama.Models = @('llama3.3:70b', 'qwen2.5:32b-instruct', 'nomic-embed-text', 'gemma4:26b-a4b-it-qat')
    $Script:Ollama.Embed = @('nomic-embed-text:latest')
    Set-Answers @('y', 'n', 'y', 'y', 'n', 'n')
    $out = Get-Out { Invoke-LlmSync }
    $out | Should -Not -Match 'THROWN'
    $c = $Script:Ollama.Calls
    $c | Should -Contain 'pull qwen3.6:35b-a3b'
    $c | Should -Contain 'pull granite4.2:3b'
    $c | Should -Not -Contain 'pull qwen3.6:35b-a3b-coding'
    $c | Should -Not -Contain 'pull gemma4:26b-a4b-it-qat'
    $c | Should -Contain 'rm llama3.3:70b'
    $c | Should -Not -Contain 'rm qwen2.5:32b-instruct'
    $c | Should -Not -Contain 'rm nomic-embed-text:latest'
    $out | Should -Match 'Embedding model'
    $out | Should -Match 'gemma4:26b-a4b-it-qat .* current'
    $lastPull = [array]::LastIndexOf([string[]]$c.ToArray(), 'pull granite4.2:3b')
    $firstRm = [array]::IndexOf([string[]]$c.ToArray(), 'rm llama3.3:70b')
    $lastPull | Should -BeLessThan $firstRm
  }
  It 'a failed pull prevents every removal' {
    $Script:Ollama.Models = @('llama3.3:70b')
    $Script:Ollama.PullFail = @('qwen3.6:35b-a3b')
    Set-Answers @('y', 'y', 'y', 'y', 'y', 'y')
    $out = Get-Out { Invoke-LlmSync }
    $out | Should -Match 'THROWN'
    $out | Should -Match 'no models were removed'
    $Script:Ollama.Calls | Should -Not -Contain 'rm llama3.3:70b'
  }
  # 1.0.2: the failure names its cause (fake registry: $Script:Live, $Script:RegDown).
  It 'a failed pull of a live tag blames the download, not the tag' {
    $Script:Ollama.Models = @('llama3.3:70b')
    $Script:Ollama.PullFail = @('qwen3.6:35b-a3b')
    $Script:Live = @('*')
    Set-Answers @('y', 'y', 'y', 'y', 'y', 'y')
    $out = Get-Out { Invoke-LlmSync }
    $out | Should -Match 'THROWN'
    $out | Should -Match 'qwen3\.6:35b-a3b +download failed \(the tag is in the registry\)'
    $out | Should -Match 'VPN,'
    $out | Should -Not -Match 'Check the tag|tag not found|registry unreachable'
    $Script:Ollama.Calls | Should -Not -Contain 'rm llama3.3:70b'
  }
  It 'a failed pull of a missing tag points at the library' {
    $Script:Ollama.Models = @('llama3.3:70b')
    $Script:Ollama.PullFail = @('qwen3.6:35b-a3b')
    Set-Answers @('y', 'y', 'y', 'y', 'y', 'y')
    $out = Get-Out { Invoke-LlmSync }
    $out | Should -Match 'qwen3\.6:35b-a3b +tag not found in the registry'
    $out | Should -Match 'Check the tag at https://ollama\.com/library'
    $out | Should -Match 'THROWN'
    $out | Should -Not -Match 'download failed|VPN,|registry unreachable'
    $Script:Ollama.Calls | Should -Not -Contain 'rm llama3.3:70b'
  }
  It 'a failed pull with the registry down says so' {
    $Script:Ollama.Models = @('llama3.3:70b')
    $Script:Ollama.PullFail = @('qwen3.6:35b-a3b')
    $Script:RegDown = $true
    Set-Answers @('y', 'y', 'y', 'y', 'y', 'y')
    $out = Get-Out { Invoke-LlmSync }
    $out | Should -Match 'qwen3\.6:35b-a3b +registry unreachable'
    $out | Should -Match 'did not answer'
    $out | Should -Match 'THROWN'
    $out | Should -Not -Match 'Check the tag|VPN,'
    $Script:Ollama.Calls | Should -Not -Contain 'rm llama3.3:70b'
  }
  It 'needs no elevation: explains instead of offering a catalogue replacement, then still pulls' {
    Mock Test-LlmAdmin { $false }
    Mock Test-LlmDataWritable { $false }
    Set-Catalog @('# Last-Updated: 2026-09-30', '32|qwen3.6:35b-a3b|24|moe|daily|yes|old')
    $before = [IO.File]::ReadAllText($Script:CatalogPath)
    Set-Answers @('y')
    $out = Get-Out { Invoke-LlmSync }
    $out | Should -Match 'no Catalogue-Generation line'
    $out | Should -Match 'Replacing it needs Administrator'
    $out | Should -Not -Match 'Back up your catalogue and replace'
    $out | Should -Not -Match 'THROWN'
    [IO.File]::ReadAllText($Script:CatalogPath) | Should -Be $before
    @(Get-ChildItem $Script:DataRoot -Filter 'models.catalog.backup-*').Count | Should -Be 0
    $Script:Ollama.Calls | Should -Contain 'pull qwen3.6:35b-a3b'
  }
  It 'guarded pull: returns the exit code and says nothing about an interruption' {
    $Script:Ollama.PullFail = @('x:1')
    $out = Get-Out { $Script:Code = Invoke-LlmGuardedPull 'x:1' 'Pull interrupted. TEST.' }
    $Script:Code | Should -Be 1
    $out | Should -Not -Match 'interrupted'
  }
  It 'guarded pull: rethrows an ordinary error without the interrupted message' {
    Mock Invoke-LlmNativeLive { throw 'boom' }
    $out = Get-Out { [void](Invoke-LlmGuardedPull 'x:1' 'Pull interrupted. TEST.') }
    $out | Should -Match 'THROWN: boom'
    $out | Should -Not -Match 'interrupted'
  }
  It 'guarded pull: a pipeline stop (Ctrl-C) prints the interrupted message and stops' {
    # A real stop would end this Pester run, so it happens in a child
    # PowerShell of the same edition that dot-sources the script.
    $harness = Join-Path $TestDrive 'stop-harness.ps1'
    $script = Join-Path (Split-Path -Parent $PSScriptRoot) 'llmstack-windows.ps1'
    [IO.File]::WriteAllText($harness, @"
. '$($script.Replace("'", "''"))'
function Invoke-LlmNativeLive { throw (New-Object System.Management.Automation.PipelineStoppedException) }
function Get-LlmOllamaExe { 'ollama.exe' }
[void](Invoke-LlmGuardedPull 'x:1' 'Pull interrupted. TEST MESSAGE.')
Write-Host 'AFTER THE PULL'
"@)
    $exe = (Get-Process -Id $PID).Path
    $out = & $exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $harness 2>&1 | Out-String
    $out | Should -Match 'Pull interrupted\. TEST MESSAGE\.'
    $out | Should -Not -Match 'AFTER THE PULL'
  }
  # 1.1.0: a cut-off pull resumes by itself while Ollama's saved progress grows.
  It 'saved progress: finished blobs plus part Completed values, not the download itself' {
    $blobs = Join-Path $Script:ModelsDir 'blobs'
    New-Item -ItemType Directory -Path $blobs -Force | Out-Null
    $h = 'sha256-' + ('a' * 64)
    [IO.File]::WriteAllBytes((Join-Path $blobs $h), (New-Object byte[] 1000))
    [IO.File]::WriteAllBytes((Join-Path $blobs "$h-partial"), (New-Object byte[] 5000))
    [IO.File]::WriteAllText((Join-Path $blobs "$h-partial-0"), '{"N":0,"Offset":0,"Size":1000000000,"Completed":100}')
    [IO.File]::WriteAllText((Join-Path $blobs "$h-partial-1"), '{"N":1,"Offset":1000000000,"Size":1000000000,"Completed":250}')
    Get-LlmSavedBytes | Should -Be 1350
  }
  It 'saved progress is unknown with no blobs folder or a part file with no Completed' {
    Get-LlmSavedBytes | Should -BeNullOrEmpty
    $blobs = Join-Path $Script:ModelsDir 'blobs'
    New-Item -ItemType Directory -Path $blobs -Force | Out-Null
    Get-LlmSavedBytes | Should -Be 0
    [IO.File]::WriteAllText((Join-Path $blobs ('sha256-' + ('b' * 64) + '-partial-0')), '{"N":0,"Offset":0}')
    Get-LlmSavedBytes | Should -BeNullOrEmpty
  }
  It 'formats amounts as GB with one decimal, or whole MB, in any culture' {
    $saved = [Threading.Thread]::CurrentThread.CurrentCulture
    try {
      [Threading.Thread]::CurrentThread.CurrentCulture = 'de-DE'
      Format-LlmBytes 3.45e9 | Should -Be '3.5 GB'
      Format-LlmBytes 350e6 | Should -Be '350 MB'
    } finally { [Threading.Thread]::CurrentThread.CurrentCulture = $saved }
  }
  Context 'resuming a cut-off pull' {
    # Each pull returns the next code and each measurement the next saved
    # total; the last of each repeats.
    BeforeEach {
      $Script:Resume = @{ Codes = (New-Object System.Collections.Generic.Queue[object]); Saved = (New-Object System.Collections.Generic.Queue[object]); LastCode = 1; LastSaved = 0 }
      function Set-Resume([object[]]$Codes, [object[]]$Saved) {
        foreach ($c in $Codes) { $Script:Resume.Codes.Enqueue($c) }; $Script:Resume.LastCode = $Codes[-1]
        foreach ($s in $Saved) { $Script:Resume.Saved.Enqueue($s) }; $Script:Resume.LastSaved = $Saved[-1]
      }
      function Get-Pulls([string]$Tag) { @($Script:Ollama.Calls | Where-Object { $_ -eq "pull $Tag" }).Count }
      Mock Invoke-LlmNativeLive {
        param([string[]]$Arguments)
        $Script:Ollama.Calls.Add(($Arguments -join ' '))
        if ($Script:Resume.Codes.Count -gt 0) { $Script:Resume.Codes.Dequeue() } else { $Script:Resume.LastCode }
      }
      Mock Get-LlmSavedBytes { if ($Script:Resume.Saved.Count -gt 0) { $Script:Resume.Saved.Dequeue() } else { $Script:Resume.LastSaved } }
      $Script:Live = @('*')
    }
    It 'progress twice, then pulled' {
      Set-Resume @(1, 1, 0) @(0, 100000000, 200000000)
      $out = Get-Out { $Script:Code = Invoke-LlmResumingPull 'q:1' 'Pull interrupted. TEST.' }
      $Script:Code | Should -Be 0
      Get-Pulls 'q:1' | Should -Be 3
      $out | Should -Match 'Attempt 1 was cut off; 100 MB more is saved\. Resuming in 0 s \(Ctrl-C stops\)\.'
      $out | Should -Match 'Attempt 2 was cut off; 100 MB more is saved'
      $out | Should -Not -Match 'Attempt 3|giving up|Giving up|interrupted'
    }
    It 'no progress: three attempts, then gives up' {
      Set-Resume @(1) @(0)
      $out = Get-Out { $Script:Code = Invoke-LlmResumingPull 'q:1' 'Pull interrupted. TEST.' }
      $Script:Code | Should -Be 1
      Get-Pulls 'q:1' | Should -Be 3
      $out | Should -Match 'Attempt 2 was cut off and saved nothing new \(2 of 3 in a row\)'
      $out | Should -Not -Match '3 of 3 in a row'
      $out | Should -Match 'No progress in 3 attempts in a row; giving up on q:1 for now\.'
    }
    It 'growth resets the no-progress count' {
      Set-Resume @(1) @(0, 0, 0, 300000000, 300000000)
      $out = Get-Out { [void](Invoke-LlmResumingPull 'q:1' 'Pull interrupted. TEST.') }
      Get-Pulls 'q:1' | Should -Be 6
      $out | Should -Match 'Attempt 3 was cut off; 300 MB more is saved'
      $out | Should -Match 'Attempt 5 was cut off and saved nothing new \(2 of 3 in a row\)'
    }
    It 'unreadable progress: ten attempts in all' {
      Set-Resume @(1) @($null)
      $out = Get-Out { $Script:Code = Invoke-LlmResumingPull 'q:1' 'Pull interrupted. TEST.' }
      $Script:Code | Should -Be 1
      Get-Pulls 'q:1' | Should -Be 10
      $out | Should -Match "Attempt 9 of 10 was cut off \(saved progress can't be read here\)"
      $out | Should -Not -Match 'Attempt 10 of 10'
      $out | Should -Match 'Giving up on q:1 for now after 10 attempts\.'
    }
    It 'progress that turns unreadable late stops at once with the real count' {
      Set-Resume @(1) @(0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, $null)
      $out = Get-Out { [void](Invoke-LlmResumingPull 'q:1' 'Pull interrupted. TEST.') }
      Get-Pulls 'q:1' | Should -Be 11
      $out | Should -Match 'Giving up on q:1 for now after 11 attempts\.'
      $out | Should -Not -Match 'after 10 attempts'
    }
    It 'the pause hook ignores a value with a trailing newline' {
      $harness = Join-Path $TestDrive 'pause-hook.ps1'
      $script = Join-Path (Split-Path -Parent $PSScriptRoot) 'llmstack-windows.ps1'
      [IO.File]::WriteAllText($harness, ". '$($script.Replace("'", "''"))'`nWrite-Host ""PAUSE=`$(`$Script:ResumePauseS)""")
      $exe = (Get-Process -Id $PID).Path
      $env:LLMSTACK_RESUME_PAUSE = "5`n"
      try { $out = & $exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $harness 2>&1 | Out-String }
      finally { Remove-Item Env:LLMSTACK_RESUME_PAUSE -ErrorAction SilentlyContinue }
      $out | Should -Match 'PAUSE=10'
    }
    It 'a tag the registry does not serve is never retried' {
      $Script:Live = @()
      Set-Resume @(1) @(0)
      $out = Get-Out { [void](Invoke-LlmResumingPull 'q:1' 'Pull interrupted. TEST.') }
      Get-Pulls 'q:1' | Should -Be 1
      $out | Should -Not -Match 'Attempt 1'
    }
    It 'sync resumes a cut-off pick, lists it as pulled and goes on to the removals' {
      $Script:Ollama.Models = @('llama3.3:70b')
      Set-Resume @(1, 1, 0) @(0, 100000000, 200000000)
      Set-Answers @('y', 'n', 'n', 'n', 'y')
      $out = Get-Out { Invoke-LlmSync }
      $out | Should -Not -Match 'THROWN'
      Get-Pulls 'qwen3.6:35b-a3b' | Should -Be 3
      $out | Should -Match 'Pulled:\s+qwen3\.6:35b-a3b'
      $Script:Ollama.Calls | Should -Contain 'rm llama3.3:70b'
    }
  }
  It 'resuming pull: a pipeline stop (Ctrl-C) during a pause prints the interrupted message and stops' {
    # A real stop would end this Pester run, so it happens in a child
    # PowerShell of the same edition that dot-sources the script.
    $harness = Join-Path $TestDrive 'resume-stop-harness.ps1'
    $script = Join-Path (Split-Path -Parent $PSScriptRoot) 'llmstack-windows.ps1'
    [IO.File]::WriteAllText($harness, @"
. '$($script.Replace("'", "''"))'
`$Script:ResumePauseS = 0
function Invoke-LlmNativeLive { 1 }
function Get-LlmOllamaExe { 'ollama.exe' }
function Get-LlmRegistryStatus { 'LIVE' }
function Get-LlmSavedBytes { [long]0 }
function Start-Sleep { throw (New-Object System.Management.Automation.PipelineStoppedException) }
[void](Invoke-LlmResumingPull 'x:1' 'Pull interrupted. TEST MESSAGE.')
Write-Host 'AFTER THE PULL'
"@)
    $exe = (Get-Process -Id $PID).Path
    $out = & $exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $harness 2>&1 | Out-String
    $out | Should -Match 'Attempt 1 was cut off'
    $out | Should -Match 'Pull interrupted\. TEST MESSAGE\.'
    $out | Should -Not -Match 'AFTER THE PULL'
  }
  It 'Ollama not running stops and changes nothing' {
    $Script:Ollama.Down = $true
    $out = Get-Out { Invoke-LlmSync }
    $out | Should -Match 'THROWN: Cannot reach Ollama.*Nothing was changed'
    @($Script:Ollama.Calls | Where-Object { $_ -match '^(pull|rm) ' }).Count | Should -Be 0
  }
  It 'a catalogue without a generation marker is replaced only on yes' {
    Set-Catalog @('# Last-Updated: 2026-09-30', '32|qwen3.6:35b-a3b|24|moe|daily|yes|old')
    $Script:Ollama.Models = @('qwen3.6:35b-a3b')
    Set-Answers @('n')
    Get-Out { Invoke-LlmSync } | Should -Match 'no Catalogue-Generation line'
    (Get-Content $Script:CatalogPath) -match '^# Catalogue-Generation:' | Should -BeNullOrEmpty
    Set-Answers @('y', 'n', 'n', 'n')
    $out = Get-Out { Invoke-LlmSync }
    (Get-Content $Script:CatalogPath) -match '^# Catalogue-Generation: ' | Should -Not -BeNullOrEmpty
    @(Get-ChildItem $Script:DataRoot -Filter 'models.catalog.backup-*').Count | Should -Be 1
    $out | Should -Match 'gemma4:26b-a4b-it-qat'
  }
  It 'an older generation is offered; the current one is not' {
    $Script:Ollama.Models = @('qwen3.6:35b-a3b')
    Set-Catalog @('# Last-Updated: 2026-09-30', '# Catalogue-Generation: 3.3.0', '32|qwen3.6:35b-a3b|24|moe|daily|yes|x')
    Set-Answers @('n')
    Get-Out { Invoke-LlmSync } | Should -Match 'is generation 3\.3\.0'
    New-Data
    Set-Catalog @('# Last-Updated: 2020-01-01', "# Catalogue-Generation: $($Script:CatalogGeneration)", '32|qwen3.6:35b-a3b|24|moe|daily|yes|x')
    Get-Out { Invoke-LlmSync } | Should -Not -Match 'Catalogue-Generation line|this script ships generation'
  }
  It 'offers an update for an outdated build and not for a current one' {
    $Script:Ollama.Models = @('qwen3.6:35b-a3b', 'gemma4:26b-a4b-it-qat')
    $Script:Ollama.Stale = @('qwen3.6:35b-a3b')
    Set-Answers @('y', 'n', 'n')
    $out = Get-Out { Invoke-LlmSync }
    $out | Should -Match 'qwen3\.6:35b-a3b .* outdated'
    $out | Should -Match 'gemma4:26b-a4b-it-qat .* current'
    $out | Should -Match 'Update qwen3\.6:35b-a3b'
    $out | Should -Not -Match 'Update gemma4'
    $Script:Ollama.Calls | Should -Contain 'pull qwen3.6:35b-a3b'
    $out | Should -Match 'Updated:\s+qwen3\.6:35b-a3b'
  }
  It 'with a manifest list, any entry is current and no entry is outdated (1.5.2)' {
    $Script:Ollama.Models = @('qwen3.6:35b-a3b', 'gemma4:26b-a4b-it-qat')
    $Script:Lists = @('qwen3.6:35b-a3b', 'gemma4:26b-a4b-it-qat')
    $Script:Ollama.Mlx = @('qwen3.6:35b-a3b')
    Set-Answers @('n', 'n', 'n')
    $out = Get-Out { Invoke-LlmSync }
    $out | Should -Not -Match 'THROWN'
    $out | Should -Match 'qwen3\.6:35b-a3b .* current'
    $out | Should -Match 'gemma4:26b-a4b-it-qat .* current'
    $out | Should -Not -Match 'Update '
    # An ID matching no entry is outdated; an MLX-style ID against a single manifest too.
    $Script:Lists = @('qwen3.6:35b-a3b')
    $Script:Ollama.Mlx = @('gemma4:26b-a4b-it-qat')
    $Script:Ollama.Stale = @('qwen3.6:35b-a3b')
    Set-Answers @('n', 'n', 'n', 'n')
    $out = Get-Out { Invoke-LlmSync }
    $out | Should -Match 'qwen3\.6:35b-a3b .* outdated'
    $out | Should -Match 'gemma4:26b-a4b-it-qat .* outdated'
  }
  It 'reads a manifest list and a single manifest from the fetched body (1.5.2)' {
    $Script:Lists = @('x:1b')
    $ids = @(Get-LlmRegistryBuildIds 'x:1b')
    $ids.Count | Should -Be 2
    $ids | Should -Contain (Get-FakeId 'x:1b' 'mlx')
    $one = @(Get-LlmRegistryBuildIds 'y:1b')
    $one.Count | Should -Be 1
    $one[0] | Should -Be (Get-FakeId 'y:1b')
    # The real fetch asks as Ollama does.
    $Script:CurlAccepts[$Script:CurlAccepts.Count - 1] | Should -BeExactly 'Accept: application/vnd.ollama.manifest.list.v2+json, application/vnd.docker.distribution.manifest.v2+json'
    # A list with no entries gives no IDs, so a pick would be unchecked.
    $Script:EmptyLists = @('z:1b')
    @(Get-LlmRegistryBuildIds 'z:1b').Count | Should -Be 0
    $Script:Ollama.Models = @('qwen3.6:35b-a3b'); $Script:Lists = @(); $Script:EmptyLists = @('qwen3.6:35b-a3b')
    Set-Answers @('n', 'n', 'n')
    Get-Out { Invoke-LlmSync } | Should -Match 'qwen3\.6:35b-a3b .* unchecked'
    $Script:RegDown = $true
    @(Get-LlmRegistryBuildIds 'y:1b').Count | Should -Be 0
  }
  It 'a failed update blocks every removal' {
    $Script:Ollama.Models = @('qwen3.6:35b-a3b', 'llama3.3:70b')
    $Script:Ollama.Stale = @('qwen3.6:35b-a3b')
    $Script:Ollama.PullFail = @('qwen3.6:35b-a3b')
    Set-Answers @('y', 'n', 'n', 'n', 'y')
    Get-Out { Invoke-LlmSync } | Should -Match 'THROWN'
    $Script:Ollama.Calls | Should -Not -Contain 'rm llama3.3:70b'
  }
  It 'an unreachable registry marks picks unchecked and carries on' {
    $Script:Ollama.Models = @('qwen3.6:35b-a3b')
    $Script:Ollama.Stale = @('qwen3.6:35b-a3b')
    $Script:RegDown = $true
    Set-Answers @('n', 'n', 'n')
    $out = Get-Out { Invoke-LlmSync }
    $out | Should -Not -Match 'THROWN'
    $out | Should -Match 'qwen3\.6:35b-a3b .* unchecked'
    $out | Should -Match 'Registry unreachable'
    $out | Should -Not -Match 'Update qwen3\.6'
  }
  It 'a disk shortfall stops before any pull' {
    Set-Hw -DiskGB 20
    $Script:Ollama.Models = @('llama3.3:70b')
    Set-Answers @('y', 'y', 'y', 'y', 'y')
    $out = Get-Out { Invoke-LlmSync }
    $out | Should -Match 'THROWN: Nothing was changed'
    @($Script:Ollama.Calls | Where-Object { $_ -match '^(pull|rm) ' }).Count | Should -Be 0
  }
}

# ===========================================================================
# 1.0.3: on ARM64, Open WebUI runs in an x64 Python under emulation.
Describe 'Open WebUI virtualenv' {
  BeforeEach {
    function New-Venv([string]$HomeDir, [switch]$NoCfg, [switch]$NoPython) {
      New-Item -ItemType Directory -Path (Join-Path $Script:VenvDir 'Scripts') -Force | Out-Null
      if (-not $NoPython) { [IO.File]::WriteAllText((Join-Path $Script:VenvDir 'Scripts\python.exe'), 'x') }
      if (-not $NoCfg) { [IO.File]::WriteAllText((Join-Path $Script:VenvDir 'pyvenv.cfg'), "home = $HomeDir`nimplementation = CPython`n") }
      [IO.File]::WriteAllText((Join-Path $Script:VenvDir 'marker'), 'x')
    }
    $Script:UvCalls = New-Object System.Collections.Generic.List[string]
    Mock Invoke-LlmUv {
      param([string[]]$Arguments)
      $Script:UvCalls.Add(($Arguments -join ' '))
      New-Item -ItemType Directory -Path (Join-Path $Script:VenvDir 'Scripts') -Force | Out-Null
      [IO.File]::WriteAllText((Join-Path $Script:VenvDir 'Scripts\python.exe'), 'x')
      [IO.File]::WriteAllText((Join-Path $Script:VenvDir 'pyvenv.cfg'), "home = C:\py\cpython-3.11.14-windows-x86_64-none`n")
      return 0
    }
  }
  It 'asks uv for an x64 Python 3.11 on ARM64 and Python 3.11 on x64' {
    $Script:Sys = @{ Arch = 'arm64' }
    Get-LlmPythonVersion | Should -Be 'cpython-3.11-windows-x86_64-none'
    $Script:Sys = @{ Arch = 'amd64' }
    Get-LlmPythonVersion | Should -Be '3.11'
  }
  It 'on ARM64 only a venv built from an x64 Python matches' {
    $Script:Sys = @{ Arch = 'arm64' }
    New-Venv 'C:\py\cpython-3.12.12-windows-aarch64-none'
    Test-LlmVenvMatches | Should -BeFalse
    New-Venv 'C:\py\cpython-3.11.14-windows-x86_64-none'
    Test-LlmVenvMatches | Should -BeTrue
    $Script:Sys = @{ Arch = 'amd64' }
    New-Venv 'C:\py\cpython-3.12.12-windows-aarch64-none'
    Test-LlmVenvMatches | Should -BeTrue
  }
  It 'a venv with no pyvenv.cfg or no python.exe never matches' {
    $Script:Sys = @{ Arch = 'amd64' }
    New-Venv 'C:\py\x' -NoCfg
    Test-LlmVenvMatches | Should -BeFalse
    Remove-Item -LiteralPath $Script:VenvDir -Recurse -Force
    New-Venv 'C:\py\x' -NoPython
    Test-LlmVenvMatches | Should -BeFalse
  }
  It 'rebuilds a native ARM64 venv with an x64 Python' {
    $Script:Sys = @{ Arch = 'arm64' }
    New-Venv 'C:\py\cpython-3.12.12-windows-aarch64-none'
    $out = Get-Out { $Script:Rebuilt = Initialize-LlmVenv }
    $Script:Rebuilt | Should -BeTrue
    Test-Path -LiteralPath (Join-Path $Script:VenvDir 'marker') | Should -BeFalse
    $Script:UvCalls | Should -Contain "venv --python cpython-3.11-windows-x86_64-none $($Script:VenvDir)"
    $out | Should -Match 'Rebuilding the Open WebUI virtualenv'
    Test-LlmVenvMatches | Should -BeTrue
  }
  It 'leaves a matching venv alone and creates a missing one' {
    $Script:Sys = @{ Arch = 'arm64' }
    New-Venv 'C:\py\cpython-3.11.14-windows-x86_64-none'
    Initialize-LlmVenv | Should -BeFalse
    Test-Path -LiteralPath (Join-Path $Script:VenvDir 'marker') | Should -BeTrue
    $Script:UvCalls.Count | Should -Be 0
    Remove-Item -LiteralPath $Script:VenvDir -Recurse -Force
    $out = Get-Out { $Script:Rebuilt = Initialize-LlmVenv }
    $Script:Rebuilt | Should -BeFalse
    $out | Should -Not -Match 'Rebuilding'
    $Script:UvCalls.Count | Should -Be 1
  }
  # Open WebUI 0.13.5 crashes at startup on Windows (dir='/tmp'), 2026-11-28.
  It 'installs Open WebUI with 0.13.5 excluded, torch from the CPU index first' {
    [void](Install-LlmWebUIPackages)
    $py = Join-Path $Script:VenvDir 'Scripts\python.exe'
    $Script:UvCalls[0] | Should -Be "pip install --python $py --upgrade torch --index-url https://download.pytorch.org/whl/cpu"
    $Script:UvCalls[1] | Should -Be "pip install --python $py --upgrade-package open-webui open-webui!=0.13.5"
  }
}

# ===========================================================================
Describe 'Catalogue refresh and validation' {
  It 'keeps order, comments dead rows in place, and suggests only as # REVIEW' {
    Set-Catalog @('# Last-Updated: 2026-01-01', '# Catalogue-Generation: 3.4.0', '# --- Daily ---', '32|qwen3.6:35b-a3b|23|moe|daily|yes|kept', '# --- Coding ---', '16|qwen3.6:14b|9|dense|coding|no|dead one')
    $Script:Live = @('qwen3.6:35b-a3b', 'qwen3.6:27b')
    [void](Get-Out { New-LlmCatalogProposal })
    $p = @(Get-Content "$($Script:CatalogPath).proposed")
    $p[[array]::IndexOf($p, '# --- Daily ---') + 1] | Should -Be '32|qwen3.6:35b-a3b|23|moe|daily|yes|kept'
    $p[[array]::IndexOf($p, '# --- Coding ---') + 1] | Should -Match '^# DEAD \(404.*qwen3\.6:14b'
    ($p -match '^# REVIEW: [^|]*\|qwen3\.6:27b\|').Count | Should -Be 1
    ($p -match '^REVIEW\|').Count | Should -Be 0
    $p | Should -Contain '# Last-Updated: 2026-01-01'
    Move-Item "$($Script:CatalogPath).proposed" $Script:CatalogPath -Force
    [void](Get-Out { New-LlmCatalogProposal })
    $p2 = @(Get-Content "$($Script:CatalogPath).proposed")
    ($p2 -match '^# REVIEW: [^|]*\|qwen3\.6:27b\|').Count | Should -Be 1
    ($p2 -match '^# --- Suggested by -RefreshCatalog').Count | Should -Be 1
  }
  It 'stamps Last-Updated only on a confirmed apply' {
    Set-Catalog @('# Last-Updated: 2026-01-01', '32|qwen3.6:35b-a3b|23|moe|daily|yes|kept')
    $Script:Live = @('qwen3.6:35b-a3b')
    Set-Answers @('n')
    [void](Get-Out { Invoke-LlmCatalogApply })
    Get-Content $Script:CatalogPath | Should -Contain '# Last-Updated: 2026-01-01'
    $Script:ProposalBuilt = $false
    Set-Answers @('y')
    [void](Get-Out { Invoke-LlmCatalogApply })
    Get-Content $Script:CatalogPath | Should -Contain "# Last-Updated: $(Get-Date -Format 'yyyy-MM-dd')"
    Test-Path "$($Script:CatalogPath).proposed" | Should -BeFalse
    @(Get-ChildItem $Script:DataRoot -Filter 'models.catalog.backup-*').Count | Should -BeGreaterThan 0
  }
  It 'never applies a leftover proposal when the registry is unreachable' {
    Set-Catalog @('# Last-Updated: 2026-01-01', '32|qwen3.6:35b-a3b|23|moe|daily|yes|kept')
    [IO.File]::WriteAllText("$($Script:CatalogPath).proposed", "# stale`n8|bogus:1b|1|dense|daily|yes|x`n")
    $before = [IO.File]::ReadAllText($Script:CatalogPath)
    $Script:RegDown = $true
    Set-Answers @('y')
    [void](Get-Out { Invoke-LlmCatalogApply })
    [IO.File]::ReadAllText($Script:CatalogPath) | Should -Be $before
  }
  It 'is offline-safe: no proposal and no change' {
    Set-Catalog @('# Last-Updated: 2026-01-01', '32|qwen3.6:35b-a3b|23|moe|daily|no|x')
    $before = [IO.File]::ReadAllText($Script:CatalogPath)
    $Script:RegDown = $true
    Get-Out { Test-LlmCatalogTags -Fix; New-LlmCatalogProposal } | Should -Not -Match 'THROWN'
    Test-Path "$($Script:CatalogPath).proposed" | Should -BeFalse
    [IO.File]::ReadAllText($Script:CatalogPath) | Should -Be $before
  }
  It '-CheckModels corrects the VERIFIED column' {
    Set-Catalog @('# Last-Updated: 2026-01-01', '32|qwen3.6:35b-a3b|23|moe|daily|no|x', '8|gone:1b|1|dense|daily|yes|y')
    $Script:Live = @('qwen3.6:35b-a3b')
    [void](Get-Out { Test-LlmCatalogTags -Fix })
    $c = Get-Content $Script:CatalogPath
    $c | Should -Contain '32|qwen3.6:35b-a3b|23|moe|daily|yes|x'
    $c | Should -Contain '8|gone:1b|1|dense|daily|no|y'
  }
}

Describe 'Catalogue suggestions from tags pages (1.2.0)' {
  It 'takes one tag per model from the tags page, skips aliases, fills SIZE and ARCH, falls back to size probes' {
    Set-Catalog @('# Last-Updated: 2026-01-01', '# Catalogue-Generation: 3.4.0', '# --- Daily ---', '32|qwen3.6:35b-a3b|23|moe|daily|yes|kept', '# --- Light ---', '4|granite4.2:3b|2.2|dense|light|yes|light', '# REVIEW: REVIEW|granite4.2:8b|REVIEW|REVIEW|REVIEW|yes|old all-REVIEW form')
    $links = @('27b', '27b-q4_K_M', '27b-coding-mtp-q4_K_M', '35b', '35b-a3b', '35b-a3b-bf16', '35b-a3b-mlx-bf16', '122b', 'latest') | ForEach-Object { "<a href=`"/library/qwen3.6:$_`" class=`"t`">$_</a>" }
    $Script:Pages['https://ollama.com/library/qwen3.6/tags'] = $links -join "`n"
    $Script:Live = @('qwen3.6:35b-a3b', 'granite4.2:3b', 'qwen3.6:27b', 'qwen3.6:27b-q4_K_M', 'qwen3.6:35b', 'qwen3.6:35b-a3b-bf16', 'qwen3.6:122b', 'granite4.2:8b', 'granite4.2:30b')
    $Script:Alias['qwen3.6:35b'] = 'qwen3.6:35b-a3b'
    $Script:Sizes['qwen3.6:27b'] = 17769076933; $Script:Sizes['qwen3.6:122b'] = 81000000000
    $out = Get-Out { New-LlmCatalogProposal }
    $p = @(Get-Content "$($Script:CatalogPath).proposed")
    $p | Should -Contain "# REVIEW: 32|qwen3.6:27b|17.8|dense|daily|yes|Auto-added $(Get-Date -Format 'yyyy-MM-dd') by -RefreshCatalog (arch unknown; capabilities unknown). Edit freely."
    @($p -like '# REVIEW: 128|qwen3.6:122b|81.0|dense|daily|*').Count | Should -Be 1
    @($p -like '# REVIEW: 4|granite4.2:30b|1.1|dense|daily|*').Count | Should -Be 1
    @($p -like '*qwen3.6:35b|*').Count | Should -Be 0
    @($p -match 'qwen3\.6:(latest|27b-q4_K_M|35b-a3b-bf16)|mtp|mlx').Count | Should -Be 0
    @($p -match 'granite4\.2:8b').Count | Should -Be 1
    @($p -match '^REVIEW\|').Count | Should -Be 0
    @($p -match '^# --- Suggested by -RefreshCatalog').Count | Should -Be 1
    $out | Should -Match 'qwen3\.6: 2 new candidate\(s\)'
    $out | Should -Match 'Tags page unavailable for granite4\.2; probed common sizes instead\.'
  }
  It 'takes the q4_K_M tag of a family that publishes only builds, with ARCH moe' {
    Set-Catalog @('# Last-Updated: 2026-01-01', '32|qwen3.6:35b-a3b|23|moe|daily|yes|kept')
    $Script:Pages['https://ollama.com/library/qwen3.6/tags'] = (@('125b-a6b-bf16', '125b-a6b-mlx-bf16', '125b-a6b-nvfp4', '125b-a6b-q4_K_M', '125b-a6b-q8_0', '125b-mlx') | ForEach-Object { "<a href=`"/library/qwen3.6:$_`">" }) -join "`n"
    $Script:Live = @('qwen3.6:35b-a3b', 'qwen3.6:125b-a6b-q4_K_M', 'qwen3.6:125b-a6b-bf16')
    $Script:Sizes['qwen3.6:125b-a6b-q4_K_M'] = 120058268427
    [void](Get-Out { New-LlmCatalogProposal })
    $p = @(Get-Content "$($Script:CatalogPath).proposed")
    @($p -like '# REVIEW: 192|qwen3.6:125b-a6b-q4_K_M|120.1|moe|daily|*').Count | Should -Be 1
    @($p -like '*qwen3.6:125b-a6b-bf16*').Count | Should -Be 0
  }
  # Independent review, 2026-11-28: an alias of a PENDING suggestion was
  # suggested again on the next refresh. A latest-only page is not unavailable.
  It 'skips aliases of kept and pending suggestions on later runs; a latest-only page has nothing new' {
    Set-Catalog @('# Last-Updated: 2026-01-01', '4|granite4.2:3b|2.2|dense|light|yes|light', '16|qwen3.6:9b|6|dense|daily|yes|x')
    $Script:Pages['https://ollama.com/library/qwen3.6/tags'] = (@('35b', '35b-a3b', '26b-a4b-it-qat', 'latest') | ForEach-Object { "<a href=`"/library/qwen3.6:$_`">" }) -join "`n"
    $Script:Pages['https://ollama.com/library/granite4.2/tags'] = '<a href="/library/granite4.2:latest">'
    $Script:Live = @('granite4.2:3b', 'granite4.2:8b', 'qwen3.6:9b', 'qwen3.6:35b', 'qwen3.6:35b-a3b', 'qwen3.6:26b-a4b-it-qat')
    $Script:Alias['qwen3.6:35b'] = 'qwen3.6:35b-a3b'
    $out = Get-Out { New-LlmCatalogProposal }
    $p = @(Get-Content "$($Script:CatalogPath).proposed")
    @($p -like '# REVIEW: 4|qwen3.6:35b-a3b|1.1|moe|daily|*').Count | Should -Be 1
    # 1.4.0: qat is a build token, so an -it-qat tag is not a separate model.
    @($p -like '*qwen3.6:26b-a4b-it-qat*').Count | Should -Be 0
    @($p -like '*qwen3.6:35b|*').Count | Should -Be 0
    @($p -like '*granite4.2:8b*').Count | Should -Be 0
    $out | Should -Match 'granite4\.2: 0 new candidate\(s\)'
    $out | Should -Not -Match 'Tags page unavailable for granite4\.2'
    Move-Item "$($Script:CatalogPath).proposed" $Script:CatalogPath -Force
    $out2 = Get-Out { New-LlmCatalogProposal }
    $p2 = @(Get-Content "$($Script:CatalogPath).proposed")
    @($p2 -like '*qwen3.6:35b|*').Count | Should -Be 0
    @($p2 -like '*qwen3.6:35b-a3b|*').Count | Should -Be 1
    $out2 | Should -Match 'qwen3\.6: 0 new candidate\(s\)'
  }
  # 1.3.0: every field filled in; -AcceptNew adds the catalogue's own
  # families' new models as live rows (Chris, 2026-11-28).
  It 'fills every field: MIN_RAM, ARCH, ROLE and NOTES (1.3.0)' {
    Set-Catalog @('# Last-Updated: 2026-01-01', '16|qwen3.6:9b|6|dense|daily|yes|x', '24|devstral-small-2:24b|15|dense|coding|yes|x', '4|nomic-embed-text:v1|0.3|dense|light|yes|x')
    $Script:Pages['https://ollama.com/library/qwen3.6/tags'] = (@('27b', '35b-a3b', '122b') | ForEach-Object { "<a href=`"/library/qwen3.6:$_`">" }) -join "`n"
    $Script:Pages['https://ollama.com/library/qwen3.6'] = '<span class="inline-flex bg-indigo-50 px-2">vision</span><span class="inline-flex bg-indigo-50 px-2">tools</span><span class="inline-flex bg-indigo-50 px-2">thinking</span>'
    $Script:Pages['https://ollama.com/library/qwen3.6:27b'] = '<span class="hidden sm:block">arch</span><span class="text-neutral-400">qwen35</span>'
    $Script:Pages['https://ollama.com/library/qwen3.6:122b'] = "<span class=`"hidden sm:block`">arch</span>`n<span class=`"text-neutral-400`">`n    qwen35moe`n  </span>"
    $Script:Pages['https://ollama.com/library/devstral-small-2/tags'] = '<a href="/library/devstral-small-2:123b">'
    $Script:Pages['https://ollama.com/library/devstral-small-2'] = '<span class="bg-indigo-50">vision</span>'
    $Script:Pages['https://ollama.com/library/nomic-embed-text'] = '<span class="bg-indigo-50">embedding</span>'
    $Script:Pages['https://ollama.com/library/nomic-embed-text/tags'] = '<a href="/library/nomic-embed-text:v2">'
    $Script:Live = @('qwen3.6:9b', 'devstral-small-2:24b', 'qwen3.6:27b', 'qwen3.6:35b-a3b', 'qwen3.6:122b', 'devstral-small-2:123b', 'nomic-embed-text:v1', 'nomic-embed-text:v2')
    $Script:Sizes['qwen3.6:27b'] = 17769076933; $Script:Sizes['qwen3.6:122b'] = 81000000000
    $out = Get-Out { New-LlmCatalogProposal }
    $p = @(Get-Content "$($Script:CatalogPath).proposed")
    $d = Get-Date -Format 'yyyy-MM-dd'
    $n = "Auto-added $d by -RefreshCatalog (arch qwen35; vision, tools, thinking). Edit freely."
    $p | Should -Contain "# REVIEW: 32|qwen3.6:27b|17.8|dense|daily|yes|$n"
    $p | Should -Contain "# REVIEW: 32|qwen3.6:27b|17.8|dense|vision|yes|$n"
    $p | Should -Contain "# REVIEW: 32|qwen3.6:27b|17.8|dense|reasoning|yes|$n"
    $p | Should -Contain "# REVIEW: 4|qwen3.6:35b-a3b|1.1|moe|daily|yes|Auto-added $d by -RefreshCatalog (arch from tag; vision, tools, thinking). Edit freely."
    $p | Should -Contain "# REVIEW: 128|qwen3.6:122b|81.0|moe|daily|yes|Auto-added $d by -RefreshCatalog (arch qwen35moe; vision, tools, thinking). Edit freely."
    $p | Should -Contain "# REVIEW: 4|devstral-small-2:123b|1.1|dense|coding|yes|Auto-added $d by -RefreshCatalog (arch unknown; vision). Edit freely."
    @($p -like '*devstral-small-2:123b*').Count | Should -Be 1
    @($p -like '*nomic-embed-text:v2*').Count | Should -Be 0
    $out | Should -Match 'nomic-embed-text: embedding models, skipped'
    @($p -match '^\d+\|qwen3\.6:(27b|35b-a3b|122b)\|').Count | Should -Be 0
  }
  It '-AcceptNew adds own-family models live, keeps discover finds and unsized rows as comments, and the new model is picked (1.3.0)' {
    Set-Catalog @('# Last-Updated: 2026-01-01', '# Catalogue-Generation: 3.4.0', '16|qwen3.6:9b|6.6|dense|daily|yes|x', '# REVIEW: REVIEW|qwen3.6:27b|REVIEW|REVIEW|REVIEW|yes|old all-REVIEW form', '# REVIEW: REVIEW|qwen3.6:gone|REVIEW|REVIEW|REVIEW|yes|no longer published', '# REVIEW: REVIEW|qwen3.6:70b|REVIEW|REVIEW|REVIEW|yes|pending, unsized', '# REVIEW: REVIEW|qwen3.6:35b-a3b|REVIEW|REVIEW|REVIEW|yes|pending, dropped off the page')
    $Script:Pages['https://ollama.com/library/qwen3.6/tags'] = "<a href=`"/library/qwen3.6:27b`">`n<a href=`"/library/qwen3.6:70b`">`n<a href=`"/library/qwen3.6:35b`">"
    $Script:Pages['https://ollama.com/library/qwen3.6'] = '<span class="bg-indigo-50">thinking</span>'
    $Script:Pages['https://ollama.com/library?sort=newest'] = "<a href=`"/library/flashy-next`">`n<a href=`"/library/embedfam`">"
    $Script:Pages['https://ollama.com/library/flashy-next/tags'] = '<a href="/library/flashy-next:125b-a6b-q4_K_M">'
    $Script:Pages['https://ollama.com/library/embedfam/tags'] = '<a href="/library/embedfam:1b">'
    $Script:Pages['https://ollama.com/library/embedfam'] = '<span class="bg-indigo-50">embedding</span>'
    $Script:Live = @('qwen3.6:9b', 'qwen3.6:27b', 'qwen3.6:70b', 'qwen3.6:35b', 'qwen3.6:35b-a3b', 'flashy-next:125b-a6b-q4_K_M', 'embedfam:1b')
    $Script:Alias['qwen3.6:35b'] = 'qwen3.6:35b-a3b'
    $Script:Sizes['qwen3.6:27b'] = 17769076933; $Script:Sizes['flashy-next:125b-a6b-q4_K_M'] = 120058268427; $Script:Sizes['qwen3.6:70b'] = -1
    $Script:Opt.AcceptNew = $true
    $out = Get-Out { New-LlmCatalogProposal -DoDiscover }
    $p = @(Get-Content "$($Script:CatalogPath).proposed")
    $d = Get-Date -Format 'yyyy-MM-dd'
    $p | Should -Contain "# --- Added by -AcceptNew on ${d}: generated rows, edit freely ---"
    $p | Should -Contain "32|qwen3.6:27b|17.8|dense|daily|yes|Auto-added $d by -RefreshCatalog (arch unknown; thinking). Edit freely."
    $p | Should -Contain "32|qwen3.6:27b|17.8|dense|reasoning|yes|Auto-added $d by -RefreshCatalog (arch unknown; thinking). Edit freely."
    @($p -match '^# REVIEW: [^|]*\|qwen3\.6:27b\|').Count | Should -Be 0
    @($p -like '# REVIEW: REVIEW|qwen3.6:gone|*').Count | Should -Be 1
    $p | Should -Contain '# REVIEW: REVIEW|qwen3.6:70b|REVIEW|REVIEW|REVIEW|yes|pending, unsized'
    @($p -like '*qwen3.6:70b|*').Count | Should -Be 1
    @($p -like '*qwen3.6:35b|*').Count | Should -Be 0
    @($p -like '# REVIEW: REVIEW|qwen3.6:35b-a3b|*').Count | Should -Be 1
    @($p -match '^\d+\|qwen3\.6:70b\|').Count | Should -Be 0
    @($p -like '# REVIEW: 192|flashy-next:125b-a6b-q4_K_M|*').Count | Should -Be 1
    @($p -match '^\d+\|flashy-next').Count | Should -Be 0
    @($p -like '*embedfam*').Count | Should -Be 0
    $out | Should -Match 'embedfam: embedding models, skipped'
    Set-Answers @('y')
    $Script:ProposalBuilt = $false
    [void](Get-Out { Invoke-LlmCatalogApply -DoDiscover })
    @(Get-Content $Script:CatalogPath | Where-Object { $_ -like '32|qwen3.6:27b|17.8|dense|daily|*' }).Count | Should -Be 1
    $Script:Opt.AcceptNew = $false
    Set-Hw -RamGB 64 -Smi @('NVIDIA GeForce RTX 4090, 24564') -Ctl @((New-Ctl 'NVIDIA GeForce RTX 4090' '10DE'))
    $rec = Get-Out { Show-LlmRecommendations }
    $rec | Should -Match 'daily: +qwen3\.6:27b'
    $rec | Should -Match 'reasoning: +qwen3\.6:27b'
    # A family page that can't be read: daily only, "capabilities unknown", nothing live.
    New-Data
    Set-Catalog @('# Last-Updated: 2026-01-01', '16|qwen3.6:9b|6.6|dense|daily|yes|x')
    $Script:Pages.Remove('https://ollama.com/library/qwen3.6')
    $Script:Opt.AcceptNew = $true
    [void](Get-Out { New-LlmCatalogProposal })
    $p2 = @(Get-Content "$($Script:CatalogPath).proposed")
    @($p2 -like '# REVIEW: 32|qwen3.6:27b|17.8|dense|daily|yes|*capabilities unknown*').Count | Should -Be 1
    @($p2 -match '^\d+\|qwen3\.6:27b\|').Count | Should -Be 0
  }
  It 'MIN_RAM rule reproduces every built-in row; -AcceptNew needs a refresh mode (1.3.0)' {
    [void](Get-Out { Show-LlmRecommendations })
    foreach ($r in (Get-LlmCatalogRows)) { Get-LlmMinRam ([string]$r.Size) | Should -Be ([string]$r.MinRam) -Because "$($r.Tag) is $($r.Size) GB" }
    Get-LlmMinRam 'REVIEW' | Should -Be 'REVIEW'
    Get-LlmMinRam '400' | Should -Be 'REVIEW'
    $Script:Opt.Recommend = $true; $Script:Opt.AcceptNew = $true
    { Invoke-LlmMain } | Should -Throw -ExpectedMessage '*-AcceptNew works only with -RefreshCatalog*'
  }
  It '-Discover reads the newest families, needs no :latest, and stops at DiscoverNewest' {
    Set-Catalog @('# Last-Updated: 2026-01-01', '32|qwen3.6:35b-a3b|23|moe|daily|yes|kept')
    $Script:Pages['https://ollama.com/library/qwen3.6/tags'] = '<a href="/library/qwen3.6:35b-a3b">'
    $idx = @('<a href="/library/qwen3.6">', '<a href="/library/flashy-next">', '<a href="/library/flashy-next">', '<a href="/library/nopage">')
    foreach ($i in 1..70) { $idx += ('<a href="/library/fam{0:D2}">' -f $i) }
    $Script:Pages['https://ollama.com/library?sort=newest'] = $idx -join "`n"
    $Script:Pages['https://ollama.com/library/flashy-next/tags'] = "<a href=`"/library/flashy-next:125b-a6b-q4_K_M`">`n<a href=`"/library/flashy-next:125b-mlx`">"
    $Script:Pages['https://ollama.com/library/fam70/tags'] = '<a href="/library/fam70:7b">'
    $Script:Live = @('qwen3.6:35b-a3b', 'flashy-next:125b-a6b-q4_K_M', 'fam70:7b')
    $Script:Sizes['flashy-next:125b-a6b-q4_K_M'] = 120058268427
    [void](Get-Out { New-LlmCatalogProposal })
    @(Get-Content "$($Script:CatalogPath).proposed" | Where-Object { $_ -match 'flashy-next' }).Count | Should -Be 0
    $out = Get-Out { New-LlmCatalogProposal -DoDiscover }
    $p = @(Get-Content "$($Script:CatalogPath).proposed")
    @($p -like '# REVIEW: 192|flashy-next:125b-a6b-q4_K_M|120.1|moe|daily|*').Count | Should -Be 1
    $out | Should -Match 'scanning the 60 newest library families'
    $out | Should -Match 'nopage: tags page unavailable'
    @($p -match 'fam70').Count | Should -Be 0
    $Script:Pages.Remove('https://ollama.com/library?sort=newest')
    Get-Out { New-LlmCatalogProposal -DoDiscover } | Should -Match 'Could not fetch the library index; skipping discovery\.'
  }
  It 'formats SIZE culture-invariantly and rounds up' {
    $old = [Threading.Thread]::CurrentThread.CurrentCulture
    try {
      [Threading.Thread]::CurrentThread.CurrentCulture = 'de-DE'
      ConvertTo-LlmSizeGb 22621314381 | Should -Be '22.7'
      ConvertTo-LlmSizeGb 81000000000 | Should -Be '81.0'
      ConvertTo-LlmSizeGb -1 | Should -Be 'REVIEW'
    } finally { [Threading.Thread]::CurrentThread.CurrentCulture = $old }
    Get-LlmManifestBytes '{"config":{"size":500},"layers":[{"size":22621313881}]}' | Should -Be 22621314381
  }
  It '-Recommend reports pending suggestions and lists only those within the budget' {
    [void](Get-Out { Show-LlmRecommendations })
    Get-Out { Show-LlmRecommendations } | Should -Not -Match 'await review'
    [IO.File]::AppendAllText($Script:CatalogPath, "# REVIEW: REVIEW|qwen3.6:27b|17.8|REVIEW|REVIEW|yes|x`n# REVIEW: REVIEW|qwen3.8-flash-next:125b-a6b-q4_K_M|120.1|moe|REVIEW|yes|x`n# REVIEW: REVIEW|granite4.2:8b|REVIEW|REVIEW|REVIEW|yes|x`n# REVIEW: 16|qwen3.5:9b-x|6.6|moe|daily|yes|x`n# REVIEW: 32|qwen3.6:27b|17.8|dense|vision|yes|x`n# REVIEW: REVIEW|unfilled:9b|5.0|REVIEW|REVIEW|yes|x`n# REVIEW: 128|bigram:1b|1.1|dense|daily|yes|x`n")
    $out = Get-Out { Show-LlmRecommendations }
    $out | Should -Match '(?m)^6 suggested model\(s\) in the catalogue await review \(# REVIEW: lines\)\. They are never picked until reviewed\.\s*$'
    # Only filled lines fit, and a dense row must be within the dense cap (~4 GB with no GPU here).
    $out | Should -Match '(?m)^  Would fit this machine: qwen3\.5:9b-x \(6\.6 GB\)\s*$'
    $out | Should -Match 'To adopt one: run \.\\llmstack-windows\.ps1 -Adopt <tag>, or delete the leading "# REVIEW: " from its rows in .*models\.catalog\.'
    $out | Should -Match '3 of them are from families already in your catalogue'
    Set-Hw -RamGB 8
    $small = Get-Out { Show-LlmRecommendations }
    $small | Should -Match '6 suggested model'
    $small | Should -Not -Match 'Would fit this machine'
    $small | Should -Not -Match 'AdoptFitting'
    # 1.5.1: with nothing fitting, the report says why and offers no adopt hint (deepthought, 2026-12-14).
    $small | Should -Match '(?m)^  None of them fits this machine: 4 are not filled in, 2 need more memory\.\s*$'
    $small | Should -Match '(?m)^  Nothing to do: they stay in the catalogue as comments\.\s*$'
    $small | Should -Not -Match 'To adopt one'
    $small | Should -Not -Match 'AcceptNew'
  }
  It '-SyncModels reports pending suggestions, also when nothing fits' {
    [void](Get-Out { Show-LlmRecommendations })
    [IO.File]::AppendAllText($Script:CatalogPath, "# REVIEW: 32|qwen3.6:27b|17.8|moe|daily|yes|x`n")
    Set-Answers @('n', 'n', 'n', 'n', 'n')
    $out = Get-Out { Invoke-LlmSync }
    $out | Should -Not -Match 'THROWN'
    $out | Should -Match '1 suggested model'
    $out | Should -Match 'Would fit this machine: qwen3\.6:27b \(17\.8 GB\)'
    Set-Catalog @('# Last-Updated: 2026-01-01', '# Catalogue-Generation: 3.4.0', '256|huge:400b|300|dense|daily|yes|x', '# REVIEW: REVIEW|qwen3.6:27b|17.8|REVIEW|REVIEW|yes|x')
    $nofit = Get-Out { Invoke-LlmSync }
    $nofit | Should -Match 'Nothing in the catalogue fits this machine'
    $nofit | Should -Match '1 suggested model'
    $nofit | Should -Match '(?m)^  None of them fits this machine: 1 is not filled in\.\s*$'
  }
}

# ===========================================================================
# 1.4.0 (deepthought, 2026-12-14): -AcceptNew had made live rows of int8
# builds, cloud tags, -it-qat duplicates and a -coding model with non-coding
# roles, and the hint offered -AcceptNew for -Discover finds it never adopts.
Describe 'Catalogue rules, re-vetting and -Adopt (1.4.0)' {
  It 'gives no candidate for hosted or build tags, skips other builds, and gives -coding only the coding role' {
    Set-Catalog @('# Last-Updated: 2026-01-01', '24|gemma4:26b-a4b-it-qat|16|moe|daily|yes|hand row', '16|qwen3.6:9b|6.6|dense|daily|yes|x')
    $Script:Pages['https://ollama.com/library/gemma4/tags'] = (@('26b-a4b', '26b-a4b-it-qat', '12b', '12b-it-qat', '31b-cloud', 'e4b-it', 'latest') | ForEach-Object { "<a href=`"/library/gemma4:$_`">" }) -join "`n"
    $Script:Pages['https://ollama.com/library/qwen3.6/tags'] = (@('35b-a3b-int8', '35b-a3b-int4', '27b-iq4_NL', '27b-coding', '27b', '27b-instruct', '40b-a2b-qat-int4', '8b-f16', '8b-fp8', 'cloud') | ForEach-Object { "<a href=`"/library/qwen3.6:$_`">" }) -join "`n"
    $caps = '<span class="bg-indigo-50">vision</span><span class="bg-indigo-50">thinking</span>'
    $Script:Pages['https://ollama.com/library/qwen3.6'] = $caps; $Script:Pages['https://ollama.com/library/gemma4'] = $caps
    $Script:Live = @('*')
    $out = Get-Out { New-LlmCatalogProposal }
    $p = @(Get-Content "$($Script:CatalogPath).proposed")
    @($p -match '^# REVIEW: \d+\|gemma4:12b\|').Count | Should -BeGreaterThan 0
    @($p -match '^# REVIEW: \d+\|gemma4:e4b-it\|').Count | Should -BeGreaterThan 0
    @($p -match 'gemma4:26b-a4b\|').Count | Should -Be 0
    @($p -match 'gemma4:12b-it-qat|cloud|int8|int4|iq4_NL|f16|fp8').Count | Should -Be 0
    @($p -match '^# REVIEW: \d+\|qwen3\.6:27b-instruct\|').Count | Should -BeGreaterThan 0
    @($p -match 'qwen3\.6:27b\|').Count | Should -Be 0
    @($p -match 'qwen3\.6:27b-coding\|').Count | Should -Be 1
    @($p -match '^# REVIEW: \d+\|qwen3\.6:27b-coding\|[0-9.]+\|dense\|coding\|').Count | Should -Be 1
    $out | Should -Match 'gemma4: 2 new candidate\(s\)'
  }
  It 'rule helpers: hosted, build (lone q4_K_M allowed), model key, coding' {
    Test-LlmHostedTag 'kimi-k3:cloud' | Should -BeTrue
    Test-LlmHostedTag 'clef:27b-cloud' | Should -BeTrue
    Test-LlmHostedTag 'qwen3.6:27b' | Should -BeFalse
    Test-LlmBuildTag 'qwen3.5:35b-a3b-int8' | Should -BeTrue
    Test-LlmBuildTag 'gemma4:12b-it-qat' | Should -BeTrue
    Test-LlmBuildTag 'kev:4b-q4_K_M' | Should -BeFalse
    Test-LlmBuildTag 'x:27b-q8_0' | Should -BeTrue
    Get-LlmModelKey 'gemma4:26b-a4b-it-qat' | Should -Be '26b-a4b'
    Get-LlmModelKey 'qwen3.6:27b-instruct' | Should -Be '27b'
    Test-LlmCodingModel 'qwen3.6:27b-coding' | Should -BeTrue
    Test-LlmCodingModel 'north-mini-code-1.0:q4_K_M' | Should -BeTrue
    Test-LlmCodingModel 'starcoder2:7b' | Should -BeTrue
    Test-LlmCodingModel 'qwen3.6:27b' | Should -BeFalse
  }
  It 're-vets generated rows and pending lines, spares edited rows, re-adds the coding model, and is idempotent' {
    $g = 'Auto-added 2026-11-28 by -RefreshCatalog (arch from tag; vision, thinking). Edit freely.'
    Set-Catalog @('# Last-Updated: 2026-01-01', '# Catalogue-Generation: 3.4.0',
      '24|gemma4:26b-a4b-it-qat|16|moe|daily|yes|hand row', '32|qwen3.6:35b-a3b|23|moe|daily|yes|hand row',
      '# --- Added by -AcceptNew on 2026-11-28: generated rows, edit freely ---',
      "4|gemma4:31b-cloud|0.1|dense|daily|yes|$g", "64|qwen3.5:35b-a3b-int8|37.8|moe|daily|yes|$g",
      "32|gemma4:26b-a4b|18.8|moe|daily|yes|$g", "16|gemma4:12b-it-qat|7.2|dense|daily|yes|$g", "16|gemma4:12b|7.6|dense|daily|yes|$g",
      "32|qwen3.6:27b-coding|17.8|dense|daily|yes|$g", "32|qwen3.6:27b-coding|17.8|dense|vision|yes|$g",
      '24|qwen3.5:27b-int4|16.1|dense|daily|yes|my own notes',
      "# REVIEW: 4|kimi-k3:cloud|0.1|dense|daily|yes|$g", "# REVIEW: 32|flint:40b-a2b-qat-int4|22.6|moe|daily|yes|$g",
      "# REVIEW: 48|flint:40b-a2b|22.9|moe|daily|yes|$g", "# REVIEW: 32|north-mini-code-1.0:q4_K_M|18.6|dense|daily|yes|$g",
      "# REVIEW: 192|qwen3.8-flash-next:125b-a6b-q4_K_M|120.1|moe|daily|yes|$g", "192|flashy:125b-a6b-q4_K_M|120.1|moe|daily|yes|$g",
      "16|gen:12b|7.6|dense|daily|yes|$g", "16|gen:12b-instruct|7.9|dense|daily|yes|$g",
      "# REVIEW: 32|gemma4:26b-a4b|18.8|moe|vision|yes|$g", "# REVIEW: 16|gemma4:12b|7.6|dense|vision|yes|$g",
      "48|allbad:27b-int8|29.6|dense|daily|yes|$g")
    $Script:Pages['https://ollama.com/library/qwen3.6/tags'] = "<a href=`"/library/qwen3.6:27b-coding`">`n<a href=`"/library/qwen3.6:35b-a3b`">"
    $Script:Pages['https://ollama.com/library/qwen3.6'] = '<span class="bg-indigo-50">vision</span><span class="bg-indigo-50">thinking</span>'
    foreach ($f in @('gemma4', 'qwen3.5')) { $Script:Pages["https://ollama.com/library/$f/tags"] = "<a href=`"/library/${f}:latest`">"; $Script:Pages["https://ollama.com/library/$f"] = ' ' }
    $Script:Pages['https://ollama.com/library/flashy/tags'] = '<a href="/library/flashy:125b-a6b-q4_K_M">'; $Script:Pages['https://ollama.com/library/flashy'] = ' '
    $Script:Pages['https://ollama.com/library/gen/tags'] = "<a href=`"/library/gen:12b`">`n<a href=`"/library/gen:12b-instruct`">"; $Script:Pages['https://ollama.com/library/gen'] = ' '
    $Script:Pages['https://ollama.com/library/allbad/tags'] = "<a href=`"/library/allbad:27b-int8`">`n<a href=`"/library/allbad:27b`">"; $Script:Pages['https://ollama.com/library/allbad'] = ' '
    $Script:Live = @('gemma4:26b-a4b-it-qat', 'qwen3.6:35b-a3b', 'gemma4:12b', 'qwen3.5:27b-int4', 'qwen3.6:27b-coding', 'flashy:125b-a6b-q4_K_M', 'gen:12b', 'allbad:27b')
    $Script:Sizes['qwen3.6:27b-coding'] = 17769076433
    $Script:Opt.AcceptNew = $true
    $out = Get-Out { New-LlmCatalogProposal }
    $p = @(Get-Content "$($Script:CatalogPath).proposed")
    $p | Should -Contain "# REJECTED (hosted on ollama.com, not local): 4|gemma4:31b-cloud|0.1|dense|daily|yes|$g"
    $p | Should -Contain "# REJECTED (a build, not a separate model): 64|qwen3.5:35b-a3b-int8|37.8|moe|daily|yes|$g"
    $p | Should -Contain "# REJECTED (another build of gemma4:26b-a4b-it-qat): 32|gemma4:26b-a4b|18.8|moe|daily|yes|$g"
    $p | Should -Contain "# REJECTED (a build, not a separate model): 16|gemma4:12b-it-qat|7.2|dense|daily|yes|$g"
    $p | Should -Contain "16|gemma4:12b|7.6|dense|daily|yes|$g"
    $p | Should -Contain "# REJECTED (role daily does not fit this model): 32|qwen3.6:27b-coding|17.8|dense|daily|yes|$g"
    $p | Should -Contain "# REJECTED (role vision does not fit this model): 32|qwen3.6:27b-coding|17.8|dense|vision|yes|$g"
    $p | Should -Contain '24|qwen3.5:27b-int4|16.1|dense|daily|yes|my own notes'
    $p | Should -Contain "# REVIEW: 48|flint:40b-a2b|22.9|moe|daily|yes|$g"
    $p | Should -Contain "# REVIEW: 192|qwen3.8-flash-next:125b-a6b-q4_K_M|120.1|moe|daily|yes|$g"
    $p | Should -Contain "192|flashy:125b-a6b-q4_K_M|120.1|moe|daily|yes|$g"
    @($p -match 'kimi-k3|flint:40b-a2b-qat-int4|north-mini-code').Count | Should -Be 0
    $p | Should -Contain "# REJECTED (another build of gen:12b): 16|gen:12b-instruct|7.9|dense|daily|yes|$g"
    $p | Should -Contain "# REJECTED (a build, not a separate model): 48|allbad:27b-int8|29.6|dense|daily|yes|$g"
    @($p -match '^# REVIEW: [^|]*\|gemma4:(26b-a4b|12b)\|').Count | Should -Be 0
    @($p -match '^\d+\|allbad:27b\|').Count | Should -BeGreaterThan 0
    @($p -match '^32\|qwen3\.6:27b-coding\|17\.8\|dense\|coding\|yes\|Auto-added ').Count | Should -Be 1
    @($p -match '^\d+\|qwen3\.6:27b-coding\|').Count | Should -Be 1
    $out | Should -Match '8 generated row\(s\) rejected, 5 suggestion line\(s\) dropped\.'
    Move-Item "$($Script:CatalogPath).proposed" $Script:CatalogPath -Force
    $out2 = Get-Out { New-LlmCatalogProposal }
    $out2 | Should -Match '0 generated row\(s\) rejected, 0 suggestion line\(s\) dropped\.'
    @(Get-Content "$($Script:CatalogPath).proposed" | Where-Object { $_ -like '# REJECTED*' }).Count | Should -Be 8
    $Script:Opt.AcceptNew = $false
    Get-Out { Show-LlmRecommendations } | Should -Match 'daily: +qwen3\.6:35b-a3b'
  }
  It 'an apply with nothing to change only offers to mark the catalogue reviewed' {
    Set-Catalog @('# Last-Updated: 2026-01-01', '32|qwen3.6:35b-a3b|23|moe|daily|yes|kept')
    $Script:Pages['https://ollama.com/library/qwen3.6/tags'] = '<a href="/library/qwen3.6:latest">'
    $Script:Live = @('qwen3.6:35b-a3b')
    Set-Answers @('n')
    $out = Get-Out { Invoke-LlmCatalogApply }
    $out | Should -Match 'No changes: the proposal matches your catalogue\.'
    $out | Should -Match 'Mark the catalogue as reviewed today \(sets Last-Updated\)\?'
    $out | Should -Not -Match 'Replace the live catalogue'
    Get-Content $Script:CatalogPath | Should -Contain '# Last-Updated: 2026-01-01'
    Test-Path "$($Script:CatalogPath).proposed" | Should -BeFalse
    $Script:ProposalBuilt = $false
    Set-Answers @('y')
    [void](Get-Out { Invoke-LlmCatalogApply })
    Get-Content $Script:CatalogPath | Should -Contain "# Last-Updated: $(Get-Date -Format 'yyyy-MM-dd')"
    Get-Content $Script:CatalogPath | Should -Contain '32|qwen3.6:35b-a3b|23|moe|daily|yes|kept'
    @(Get-ChildItem $Script:DataRoot -Filter 'models.catalog.backup-*').Count | Should -BeGreaterThan 0
  }
  It '-Adopt makes named suggestions live; any refusal changes nothing' {
    $g = 'Auto-added 2026-12-14 by -RefreshCatalog (arch from tag; vision, tools, thinking). Edit freely.'
    Set-Catalog @('# Last-Updated: 2026-01-01', '# Catalogue-Generation: 3.4.0', '4|granite4.2:3b|2.2|dense|light|yes|light', '32|qwen3.6:35b-a3b|23|moe|daily|yes|kept',
      "# REVIEW: 48|qwen4:35b-a3b|37.0|moe|daily|yes|$g", "# REVIEW: 48|qwen4:35b-a3b|37.0|moe|vision|yes|$g", "# REVIEW: 48|qwen4:35b-a3b|37.0|moe|reasoning|yes|$g",
      "# REVIEW: 48|flint:40b-a2b|22.9|moe|daily|yes|$g", "# REVIEW: 4|kimi-k3:cloud|0.1|dense|daily|yes|$g", '# REVIEW: REVIEW|granite4.2:8b|REVIEW|REVIEW|REVIEW|yes|old',
      "# REVIEW: 16|gemma4:12b-it-qat|7.2|dense|daily|yes|$g", "# REVIEW: 32|qwen3.6:35b-a3b|23|moe|vision|yes|$g", "# REVIEW: 8|kev:4b-q4_K_M|2.8|dense|daily|yes|$g")
    $before = [IO.File]::ReadAllText($Script:CatalogPath)
    $cases = @{ 'nope:1b' = 'not a pending suggestion'; 'kimi-k3:cloud' = 'hosted on ollama.com, not local'; 'granite4.2:8b' = 'has unfilled fields'; 'gemma4:12b-it-qat' = 'a build, not a separate model'; 'qwen3.6:35b-a3b' = 'already in the catalogue' }
    foreach ($t in $cases.Keys) {
      Set-Answers @('y')
      $o = Get-Out { Invoke-LlmAdopt @($t) }
      $o | Should -Match ([regex]::Escape("  ${t}: $($cases[$t])"))
      [IO.File]::ReadAllText($Script:CatalogPath) | Should -Be $before
    }
    Set-Answers @('y')
    Get-Out { Invoke-LlmAdopt @('qwen4:35b-a3b,nope:1b') } | Should -Match 'THROWN: Nothing was adopted'
    [IO.File]::ReadAllText($Script:CatalogPath) | Should -Be $before
    Set-Answers @('n')
    Get-Out { Invoke-LlmAdopt @('qwen4:35b-a3b') } | Should -Not -Match 'THROWN'
    [IO.File]::ReadAllText($Script:CatalogPath) | Should -Be $before
    Set-Answers @('y')
    $o = Get-Out { Invoke-LlmAdopt @('qwen4:35b-a3b', 'flint:40b-a2b,kev:4b-q4_K_M') }
    $o | Should -Match '(?m)^Picks on this machine:'
    $o | Should -Match '(?m)^  daily: +qwen3\.6:35b-a3b -> qwen4:35b-a3b\s*$'
    $o | Should -Match '(?m)^  light: +granite4\.2:3b \(unchanged\)\s*$'
    $o | Should -Match 'Run \.\\llmstack-windows\.ps1 -SyncModels to pull the new picks\.'
    $c = @(Get-Content $Script:CatalogPath); $d = Get-Date -Format 'yyyy-MM-dd'
    $c | Should -Contain "# --- Adopted by -Adopt on $d ---"
    foreach ($r in @('daily', 'vision', 'reasoning')) { $c | Should -Contain "48|qwen4:35b-a3b|37.0|moe|$r|yes|$g" }
    $c | Should -Contain "48|flint:40b-a2b|22.9|moe|daily|yes|$g"
    $c | Should -Contain "8|kev:4b-q4_K_M|2.8|dense|daily|yes|$g"
    @($c -match '^# REVIEW: [^|]*\|(qwen4:35b-a3b|flint:40b-a2b)\|').Count | Should -Be 0
    @($c -like '# REVIEW: 4|kimi-k3:cloud|*').Count | Should -Be 1
    $c | Should -Contain "# Last-Updated: $d"
    Get-Out { Show-LlmRecommendations } | Should -Match 'daily: +qwen4:35b-a3b'
  }
  It 'independent review cases: key seeds, absent tags, padded -Adopt, missing date, no final newline' {
    $Script:Pages['https://ollama.com/library/qwen3.6'] = ' '
    Set-Catalog @('# Last-Updated: 2026-01-01', '16|qwen3.6:9b|6.6|dense|daily|yes|x', '# REVIEW: 24|qwen3.6:27b|17.8|dense|daily|yes|pending')
    $Script:Pages['https://ollama.com/library/qwen3.6/tags'] = "<a href=`"/library/qwen3.6:27b`">`n<a href=`"/library/qwen3.6:27b-instruct`">"
    $Script:Live = @('qwen3.6:9b', 'qwen3.6:27b', 'qwen3.6:27b-instruct')
    $Script:Opt.AcceptNew = $true
    [void](Get-Out { New-LlmCatalogProposal })
    $p = @(Get-Content "$($Script:CatalogPath).proposed")
    @($p -match '^\d+\|qwen3\.6:27b\|').Count | Should -BeGreaterThan 0
    @($p -match 'qwen3\.6:27b-instruct').Count | Should -Be 0
    Move-Item "$($Script:CatalogPath).proposed" $Script:CatalogPath -Force
    Get-Out { New-LlmCatalogProposal } | Should -Match '0 generated row\(s\) rejected, 0 suggestion line\(s\) dropped\.'
    $Script:Opt.AcceptNew = $false
    $g = 'Auto-added 2026-11-28 by -RefreshCatalog (arch from tag; vision). Edit freely.'
    Set-Catalog @('# Last-Updated: 2026-01-01', '16|qwen3.6:9b|6.6|dense|daily|yes|x', "32|qwen3.6:27b-coding|17.8|dense|daily|yes|$g")
    $Script:Pages['https://ollama.com/library/qwen3.6/tags'] = '<a href="/library/qwen3.6:27b-coding">'
    $Script:Live = @('qwen3.6:9b', 'qwen3.6:27b-coding')
    [void](Get-Out { New-LlmCatalogProposal })
    @(Get-Content "$($Script:CatalogPath).proposed" | Where-Object { $_ -match '^# REVIEW: \d+\|qwen3\.6:27b-coding\|[0-9.]+\|dense\|coding\|' }).Count | Should -Be 1
    Set-Catalog @('# Last-Updated: 2026-01-01', '16|qwen3.6:9b|6.6|dense|daily|yes|x', '# REVIEW: 48 | qwen4:35b-a3b | 37.0 | moe | daily | yes | x')
    Set-Answers @('y')
    Get-Out { Invoke-LlmAdopt @('qwen4:35b-a3b') } | Should -Not -Match 'THROWN'
    @(Get-Content $Script:CatalogPath | Where-Object { $_ -match '^48 \| qwen4:35b-a3b \|' }).Count | Should -Be 1
    Get-Out { Invoke-LlmAdopt @(',') } | Should -Match 'THROWN: -Adopt needs a tag'
    Set-Catalog @('16|qwen3.6:9b|6.6|dense|daily|yes|x', '# REVIEW: 48|qwen4:35b-a3b|37.0|moe|daily|yes|x')
    Set-Answers @('y')
    [void](Get-Out { Invoke-LlmAdopt @('qwen4:35b-a3b') })
    @(Get-Content $Script:CatalogPath)[0] | Should -Be "# Last-Updated: $(Get-Date -Format 'yyyy-MM-dd')"
    [IO.File]::WriteAllText($Script:CatalogPath, "# Last-Updated: 2026-01-01`r`n32|qwen3.6:35b-a3b|23|moe|daily|yes|kept")
    $Script:Pages['https://ollama.com/library/qwen3.6/tags'] = '<a href="/library/qwen3.6:latest">'
    $Script:Live = @('qwen3.6:35b-a3b')
    Set-Answers @('n')
    Get-Out { Invoke-LlmCatalogApply } | Should -Match 'No changes: the proposal matches your catalogue\.'
    # Two pending builds of one model: the first in catalogue order is accepted; a padded pending line goes when accepted.
    Set-Catalog @('# Last-Updated: 2026-01-01', '16|qwen3.6:9b|6.6|dense|daily|yes|x', '# REVIEW: 24|qwen3.6:27b|17.8|dense|daily|yes|p', '# REVIEW: 24|qwen3.6:27b-instruct|17.9|dense|daily|yes|p', '# REVIEW: 4 | qwen3.6:14b | 9.0 | dense | daily | yes | padded')
    $Script:Pages['https://ollama.com/library/qwen3.6/tags'] = "<a href=`"/library/qwen3.6:27b`">`n<a href=`"/library/qwen3.6:27b-instruct`">`n<a href=`"/library/qwen3.6:14b`">"
    $Script:Live = @('qwen3.6:9b', 'qwen3.6:27b', 'qwen3.6:27b-instruct', 'qwen3.6:14b')
    $Script:Opt.AcceptNew = $true
    [void](Get-Out { New-LlmCatalogProposal })
    $p = @(Get-Content "$($Script:CatalogPath).proposed")
    @($p -match '^\d+\|qwen3\.6:27b\|').Count | Should -BeGreaterThan 0
    @($p -match '^\d+\|qwen3\.6:27b-instruct\|').Count | Should -Be 0
    @($p -match '^\d+\|qwen3\.6:14b\|').Count | Should -BeGreaterThan 0
    @($p -match '^# REVIEW: .*qwen3\.6:14b').Count | Should -Be 0
    $Script:Opt.AcceptNew = $false
  }
  It '-Adopt is a mode of its own' {
    $Script:Opt.Adopt = @('x:1b'); $Script:Opt.Recommend = $true
    { Invoke-LlmMain } | Should -Throw -ExpectedMessage '*Choose one mode*'
    $Script:Opt.Recommend = $false; $Script:Opt.AcceptNew = $true
    { Invoke-LlmMain } | Should -Throw -ExpectedMessage '*-AcceptNew works only with -RefreshCatalog*'
  }
  It 'the pending report names -Adopt, counts own families, and applies the dense cap' {
    [void](Get-Out { Show-LlmRecommendations })
    [IO.File]::AppendAllText($Script:CatalogPath, "# REVIEW: 48|qwen4:35b-a3b|37.0|moe|daily|yes|x`n# REVIEW: 48|bigdense:27b|29.6|dense|daily|yes|x`n# REVIEW: 32|qwen3.6:27b|17.8|REVIEW|daily|yes|x`n")
    $out = Get-Out { Show-LlmRecommendations }
    $out | Should -Match 'Dense model cap'
    $out | Should -Match '(?m)^3 suggested model'
    $out | Should -Match 'To adopt one: run \.\\llmstack-windows\.ps1 -Adopt <tag>, or delete the leading "# REVIEW: " from its rows in .*models\.catalog\.'
    $out | Should -Match '(?m)^  1 of them are from families already in your catalogue: \.\\llmstack-windows\.ps1 -RefreshCatalogApply -AcceptNew adopts those\.'
    $out | Should -Match 'Would fit this machine: .*qwen4:35b-a3b \(37\.0 GB\)'
    $out | Should -Not -Match 'bigdense'
    $out | Should -Not -Match 'Would fit this machine: .*qwen3\.6:27b'
    $out | Should -Not -Match 'To adopt them'
    $out | Should -Match 'To adopt every one that would fit: run \.\\llmstack-windows\.ps1 -AdoptFitting\.'
  }
  It 'says why nothing fits, with every reason and singular forms, and offers no adopt hint (1.5.1)' {
    Set-Catalog @('# Last-Updated: 2026-01-01', '# Catalogue-Generation: 3.4.0', '4|granite4.2:3b|2.2|dense|light|yes|x',
      '# REVIEW: 128|nemotron-3.5-super:120b-a12b|90.2|moe|daily|yes|x', '# REVIEW: 128|nemotron-3.5-super:120b-a12b|90.2|moe|vision|yes|x',
      '# REVIEW: 192|qwen3.8-flash-next:125b-a6b-q4_K_M|120.1|moe|daily|yes|x', '# REVIEW: 64|overbudget:70b|63.5|moe|daily|yes|x',
      '# REVIEW: 64|densey:27b|17.8|dense|daily|yes|x', '# REVIEW: 128|granite4.2:3b|2.2|dense|daily|yes|x',
      '# REVIEW: 64|cloudy:1t-cloud|1.0|moe|daily|yes|x', '# REVIEW: 32|half:27b|17.8|moe|daily|yes|x', '# REVIEW: REVIEW|half:27b|17.8|moe|REVIEW|yes|x')
    $out = Get-Out { Show-LlmRecommendations }
    $out | Should -Not -Match 'THROWN'
    $out | Should -Match '(?m)^7 suggested model'
    $out | Should -Match "(?m)^  None of them fits this machine: 2 can't be adopted, 1 is not filled in, 2 need more memory, 1 is over the model budget, 1 is dense and over the dense cap\.\s*$"
    $out | Should -Not -Match 'To adopt'
    # Independent review: refused before unfilled, budget before the dense cap, the first line decides, a build is refused.
    Set-Catalog @('# Last-Updated: 2026-01-01', '# Catalogue-Generation: 3.4.0', '4|granite4.2:3b|2.2|dense|light|yes|x',
      '# REVIEW: REVIEW|granite4.2:3b|2.2|dense|REVIEW|yes|x', '# REVIEW: 128|x:9b-int8|5.0|moe|daily|yes|x', '# REVIEW: 64|bigd:60b|60.0|dense|daily|yes|x',
      '# REVIEW: 128|tworow:70b|50.0|moe|daily|yes|x', '# REVIEW: 64|tworow:70b|50.0|moe|vision|yes|x', '# REVIEW: 64|overb:70b|50.0|moe|daily|yes|x')
    $out = Get-Out { Show-LlmRecommendations }
    $out | Should -Match '(?m)^5 suggested model'
    $out | Should -Match "(?m)^  None of them fits this machine: 2 can't be adopted, 1 needs more memory, 2 are over the model budget\.\s*$"
    # The count and the reasons agree on short lines and on tags that differ only in case.
    Set-Catalog @('4|granite4.2:3b|2.2|dense|light|yes|x', '# REVIEW: 8|a:1b', '# REVIEW: 128|b:1b|1.0|moe|daily|yes|x', '# REVIEW: 128|Foo:1b|1.0|moe|daily|yes|x', '# REVIEW: 128|foo:1b|1.0|moe|daily|yes|x')
    $out = Get-Out { Show-LlmRecommendations }
    $out | Should -Match '(?m)^4 suggested model'
    $out | Should -Match '(?m)^  None of them fits this machine: 1 is not filled in, 3 need more memory\.\s*$'
    Set-Catalog @('4|granite4.2:3b|2.2|dense|light|yes|x', '# REVIEW: 128|nemotron-3.5-super:120b-a12b|90.2|moe|daily|yes|x')
    Get-Out { Show-LlmRecommendations } | Should -Match '(?m)^  None of them fits this machine: 1 needs more memory\.\s*$'
    Set-Catalog @('4|granite4.2:3b|2.2|dense|light|yes|x', '# REVIEW: 64|densey:27b|17.8|dense|daily|yes|x', '# REVIEW: 64|densey:30b|19.9|dense|daily|yes|x')
    Get-Out { Show-LlmRecommendations } | Should -Match '(?m)^  None of them fits this machine: 2 are dense and over the dense cap\.\s*$'
  }
  It '-AdoptFitting adopts exactly what fits and -Adopt would take, and prints pick changes (1.5.0)' {
    $g = 'Auto-added 2026-12-14 by -RefreshCatalog (arch from tag; tools). Edit freely.'
    Set-Catalog @('# Last-Updated: 2026-01-01', '# Catalogue-Generation: 3.4.0', '4|granite4.2:3b|2.2|dense|light|yes|light', '32|qwen3.6:35b-a3b|23|moe|daily|yes|kept',
      "# REVIEW: 48|qwen4:35b-a3b|37.0|moe|daily|yes|$g", "# REVIEW: 48|qwen4:35b-a3b|37.0|moe|vision|yes|$g", "# REVIEW: 48|qwen4:35b-a3b|37.0|moe|reasoning|yes|$g",
      "# REVIEW: 48|bigdense:27b|29.6|dense|daily|yes|$g", '# REVIEW: REVIEW|unfilled:9b|5.0|REVIEW|REVIEW|yes|x',
      "# REVIEW: 4|kimi-k3:cloud|0.1|dense|daily|yes|$g", "# REVIEW: 192|huge:200b-a10b|120.0|moe|daily|yes|$g",
      "# REVIEW: 8|small:8b-a1b|5.0|moe|coding|yes|$g", "# REVIEW: 32|qwen3.6:35b-a3b|23|moe|vision|yes|$g",
      "# REVIEW: 16|part:9b-a1b|6.0|moe|daily|yes|$g", '# REVIEW: REVIEW|part:9b-a1b|6.0|moe|vision|yes|x', "# REVIEW: 16|caps:9b-a1b|6.0|MoE|daily|yes|$g")
    $before = [IO.File]::ReadAllText($Script:CatalogPath)
    Set-Answers @('n')
    $o = Get-Out { Invoke-LlmAdoptFitting }
    $o | Should -Not -Match 'THROWN'
    $o | Should -Match '(?m)^These 2 model\(s\) fit this machine:'
    $o | Should -Match '(?m)^  qwen4:35b-a3b \(37\.0 GB, moe, daily, vision, reasoning\)'
    $o | Should -Match '(?m)^  small:8b-a1b \(5\.0 GB, moe, coding\)'
    $o | Should -Not -Match 'bigdense|unfilled|kimi|huge|part:9b|caps:9b|(?m)^  qwen3\.6:35b-a3b \('
    (Get-Out { Show-LlmRecommendations }) -split "`n" | Where-Object { $_ -match 'Would fit this machine' } | Should -Not -Match 'part:9b|caps:9b|qwen3\.6:35b-a3b'
    [IO.File]::ReadAllText($Script:CatalogPath) | Should -Be $before
    Set-Answers @('y')
    $o = Get-Out { Invoke-LlmAdoptFitting }
    $c = @(Get-Content $Script:CatalogPath); $d = Get-Date -Format 'yyyy-MM-dd'
    $c | Should -Contain "# --- Adopted by -AdoptFitting on $d ---"
    foreach ($r in @('daily', 'vision', 'reasoning')) { $c | Should -Contain "48|qwen4:35b-a3b|37.0|moe|$r|yes|$g" }
    $c | Should -Contain "8|small:8b-a1b|5.0|moe|coding|yes|$g"
    foreach ($t in @('bigdense:27b', 'unfilled:9b', 'kimi-k3:cloud', 'huge:200b-a10b')) { @($c | Where-Object { $_ -like "# REVIEW: *|$t|*" }).Count | Should -BeGreaterThan 0 }
    $o | Should -Match '(?m)^  daily: +qwen3\.6:35b-a3b -> qwen4:35b-a3b\s*$'
    $o | Should -Match '(?m)^  coding: +\(none\) -> small:8b-a1b\s*$'
    $o | Should -Match '(?m)^  light: +granite4\.2:3b \(unchanged\)\s*$'
    $o | Should -Match 'Run \.\\llmstack-windows\.ps1 -SyncModels to pull the new picks\.'
    $c | Should -Contain "# Last-Updated: $d"
    @(Get-ChildItem $Script:DataRoot -Filter 'models.catalog.backup-*').Count | Should -BeGreaterThan 0
    (Get-Out { Show-LlmRecommendations }) -split "`n" | Where-Object { $_ -match 'Would fit this machine' } | Should -Not -Match 'kimi'
    $after = [IO.File]::ReadAllText($Script:CatalogPath)
    Set-Answers @('y')
    Get-Out { Invoke-LlmAdoptFitting } | Should -Match 'No pending suggestion fits this machine; nothing to adopt\.'
    [IO.File]::ReadAllText($Script:CatalogPath) | Should -Be $after
    [IO.File]::AppendAllText($Script:CatalogPath, "# REVIEW: 16|tiny:3b|2.0|dense|light|yes|$g`n")
    Set-Answers @('y')
    Get-Out { Invoke-LlmAdopt @('tiny:3b') } | Should -Match '(?m)^No pick changed\.'
  }
  It '-AdoptFitting is a mode of its own' {
    $Script:Opt.AdoptFitting = $true; $Script:Opt.Recommend = $true
    { Invoke-LlmMain } | Should -Throw -ExpectedMessage '*Choose one mode*'
    $Script:Opt.Recommend = $false; $Script:Opt.Adopt = @('x:1b')
    { Invoke-LlmMain } | Should -Throw -ExpectedMessage '*Choose one mode*'
  }
}

# ===========================================================================
Describe 'Status' {
  It 'reports every component down, with the local SearXNG caveat' {
    Mock Test-LlmUrl { $false }
    Mock Get-LlmServiceStatus { 'not installed' }
    Resolve-LlmSettings
    $out = Get-Out { Show-LlmStatus }
    $out | Should -Match 'Ollama +\(:11434\) +DOWN +service: not installed'
    $out | Should -Match 'Open WebUI +\(:8080\) +DOWN'
    $out | Should -Match 'SearXNG +\(local\) +DOWN +Docker Desktop container \(runs after sign-in\)'
  }
  It 'reads the config for ports and remote SearXNG' {
    Mock Test-LlmUrl { $true }
    Mock Get-LlmServiceStatus { 'Running' }
    [IO.File]::WriteAllText($Script:ConfigFile, '{ "WebUIPort": 3000, "SearxngMode": "remote", "SearxngUrl": "http://10.0.0.5:8899" }')
    Resolve-LlmSettings
    $out = Get-Out { Show-LlmStatus }
    $out | Should -Match 'Open WebUI +\(:3000\) +UP +service: Running'
    $out | Should -Match 'SearXNG +\(remote\) +UP +http://10\.0\.0\.5:8899'
  }
}

# ===========================================================================
Describe 'Services and secrets' {
  It 'creates a shawl service under its own virtual account, auto-start, restart on failure' {
    $Script:Native = New-Object System.Collections.Generic.List[string]
    Mock Remove-LlmService { }
    Mock Invoke-LlmNative { param([string]$Exe, [string[]]$Arguments) $Script:Native.Add("$([IO.Path]::GetFileName($Exe)) $($Arguments -join ' ')"); [pscustomobject]@{ Code = 0; Output = @() } }
    Install-LlmService -Name 'llmstack-ollama' -Display 'D' -Description 'X' -Exe 'C:\p\ollama.exe' -ExeArgs @('serve') -Environment @('OLLAMA_HOST=127.0.0.1:11434') -Cwd 'C:\p'
    $shawl = @($Script:Native | Where-Object { $_ -like 'shawl.exe add *' })
    $shawl.Count | Should -Be 1
    $shawl[0] | Should -Match '--name llmstack-ollama --restart'
    $shawl[0] | Should -Match '--kill-process-tree'
    $shawl[0] | Should -Match '--env OLLAMA_HOST=127\.0\.0\.1:11434'
    $shawl[0] | Should -Match '-- C:\\p\\ollama\.exe serve$'
    ($Script:Native -join "`n") | Should -Match 'sc\.exe config llmstack-ollama start= auto obj= NT SERVICE\\llmstack-ollama'
    ($Script:Native -join "`n") | Should -Match 'sc\.exe failure llmstack-ollama .*restart/5000'
  }
  It 'keeps the Open WebUI secret out of the service settings, and reuses it' {
    $Script:Envs = @()
    Mock Install-LlmUv { }
    Mock Invoke-LlmUv { 0 }
    Mock Install-LlmWebUIPackages { $true }
    Mock Invoke-LlmIcacls { }
    Mock Set-LlmFirewallRule { }
    Mock Start-LlmService { }
    New-Item -ItemType File -Path (Join-Path $Script:VenvDir 'Scripts\python.exe') -Force | Out-Null
    Mock Install-LlmService { $Script:Envs = $Environment }
    $Script:Sys = Get-LlmSystem
    Resolve-LlmSettings
    [void](Get-Out { Install-LlmWebUI })
    ($Script:Envs -join ' ') | Should -Not -Match 'SECRET'
    $Script:Envs | Should -Contain 'SEARXNG_QUERY_URL=http://127.0.0.1:8888/search?q=<query>'
    $Script:Envs | Should -Contain 'ENABLE_WEB_SEARCH=true'
    $key = [IO.File]::ReadAllText($Script:SecretFile)
    $key | Should -Match '^[0-9a-f]{64}$'
    [void](Get-Out { Install-LlmWebUI })
    [IO.File]::ReadAllText($Script:SecretFile) | Should -Be $key
  }
  It 'turns web search off with -NoWebSearch' {
    $Script:Envs = @()
    Mock Install-LlmUv { }
    Mock Install-LlmWebUIPackages { $true }
    Mock Invoke-LlmIcacls { }
    Mock Set-LlmFirewallRule { }
    Mock Start-LlmService { }
    New-Item -ItemType File -Path (Join-Path $Script:VenvDir 'Scripts\python.exe') -Force | Out-Null
    Mock Install-LlmService { $Script:Envs = $Environment }
    $Script:Sys = Get-LlmSystem
    $Script:Opt.NoWebSearch = $true
    Resolve-LlmSettings
    [void](Get-Out { Install-LlmWebUI })
    $Script:Envs | Should -Contain 'ENABLE_WEB_SEARCH=false'
    ($Script:Envs -join ' ') | Should -Not -Match 'SEARXNG_QUERY_URL'
  }
  It 'generates 64 hex characters of randomness, differently each time' {
    $a = New-LlmSecretKey; $b = New-LlmSecretKey
    $a | Should -Match '^[0-9a-f]{64}$'
    $a | Should -Not -Be $b
  }
  It 'writes ASCII .cmd commands that call the installed script' {
    $Script:ProgramRoot = Join-Path $TestDrive 'prog'
    $Script:BinDir = Join-Path $Script:ProgramRoot 'bin'
    $Script:InstalledScript = Join-Path $Script:ProgramRoot $Script:ScriptName
    New-Item -ItemType Directory -Path $Script:BinDir -Force | Out-Null
    Mock Add-LlmMachinePath { }
    Mock Copy-Item { }
    Install-LlmCommands
    foreach ($n in @('llmstatus', 'llmstart', 'llmstop', 'llmupgrade')) {
      $f = Join-Path $Script:BinDir "$n.cmd"
      Test-Path $f | Should -BeTrue
      [IO.File]::ReadAllText($f) | Should -Match ([regex]::Escape("..\$($Script:ScriptName)"))
    }
    [IO.File]::ReadAllText((Join-Path $Script:BinDir 'llmstatus.cmd')) | Should -Match ' -Status'
  }
  It 'writes a compose file with SearXNG on loopback only' {
    Resolve-LlmSettings
    Write-LlmCompose
    $c = [IO.File]::ReadAllText($Script:ComposeFile)
    $c | Should -Match '"127\.0\.0\.1:8888:8080"'
    $c | Should -Match 'restart: unless-stopped'
    $c | Should -Not -Match '\\'
  }
  It 'installs no Docker Desktop without an explicit yes, even with -Yes' {
    $Script:AssumeYes = $true
    $Script:ProgramFilesDir = Join-Path $TestDrive 'nopf'
    Mock Save-LlmDownload { }
    Resolve-LlmSettings
    Set-Answers @('')
    $out = Get-Out { Request-LlmDockerDesktop; [void](Install-LlmSearxng) }
    $out | Should -Match 'needs Docker Desktop'
    $Script:InstallDockerDesktop | Should -BeFalse
    Should -Invoke Save-LlmDownload -Times 0
  }
  It 'declining Docker Desktop turns web search off in Open WebUI and the saved config' {
    $Script:ProgramFilesDir = Join-Path $TestDrive 'nopf'
    $Script:Envs = @()
    Mock Install-LlmUv { }
    Mock Install-LlmWebUIPackages { $true }
    Mock Invoke-LlmIcacls { }
    Mock Set-LlmFirewallRule { }
    Mock Start-LlmService { }
    Mock Install-LlmService { $Script:Envs = $Environment }
    New-Item -ItemType File -Path (Join-Path $Script:VenvDir 'Scripts\python.exe') -Force | Out-Null
    $Script:Sys = Get-LlmSystem
    Resolve-LlmSettings
    Set-Answers @('n')
    $out = Get-Out { Request-LlmDockerDesktop }
    $out | Should -Match 'Web search is off'
    $out | Should -Match '-SearxngPort 8888'
    $out | Should -Match 'Admin Panel > Settings > Web Search'
    $Script:Cfg.SearxngMode | Should -Be 'off'
    [void](Get-Out { Install-LlmWebUI })
    $Script:Envs | Should -Contain 'ENABLE_WEB_SEARCH=false'
    ($Script:Envs -join ' ') | Should -Not -Match 'SEARXNG_QUERY_URL'
    Save-LlmConfig
    ([IO.File]::ReadAllText($Script:ConfigFile) | ConvertFrom-Json).SearxngMode | Should -Be 'off'
    Install-LlmSearxng | Should -BeTrue
  }
  It 'accepting Docker Desktop keeps local search and installs it at the SearXNG step' {
    $Script:ProgramFilesDir = Join-Path $TestDrive 'nopf'
    $Script:Sys = Get-LlmSystem
    Mock Save-LlmDownload { }
    Mock Start-Process { [pscustomobject]@{ ExitCode = 0 } }
    Resolve-LlmSettings
    Set-Answers @('y')
    [void](Get-Out { Request-LlmDockerDesktop })
    $Script:InstallDockerDesktop | Should -BeTrue
    $Script:Cfg.SearxngMode | Should -Be 'local'
    $out = Get-Out { $Script:Ready = Install-LlmSearxng }
    $Script:Ready | Should -BeFalse
    $out | Should -Match 'Docker Desktop installed'
    Should -Invoke Save-LlmDownload -Times 1
  }
}

} # Describe 'llmstack-windows.ps1'
