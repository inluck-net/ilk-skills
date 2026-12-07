# Tests: bootstrap.ps1 -Apply MERGES the provider env into settings.json
# (parity with bootstrap.sh, e6783149), never replaces the file.
#
# The defect: Write-WorkerConfig wrote {"env": {BASE_URL, AUTH_TOKEN, MODEL}}
# over the whole file, so a provider switch on Windows silently dropped the
# worker's hooks (disarming the PreToolUse guards), theme and permission flags.
# bootstrap.sh has merged since Sep 1; the PowerShell twin never did.
#
# Pinned:
#   1. top-level keys survive, including nested hooks at full depth;
#   2. non-provider env keys survive;
#   3. every old ANTHROPIC_* and CLAUDE_CODE_* env key is gone, and the three
#      new provider keys are set;
#   4. the pre-ilk backup is still taken;
#   5. an unparseable file is treated as empty (as bootstrap.sh does), with
#      its bytes kept in the backup;
#   6. a home with no settings.json gets the provider env only.
# Run: powershell.exe -NoProfile -ExecutionPolicy Bypass -File tools/claude-worker/tests/test_bootstrap_merges_settings.ps1

$ErrorActionPreference = "Stop"

$Bootstrap = Join-Path $PSScriptRoot "..\bootstrap.ps1"
$passed = 0
$failed = 0

function Assert-Eq($label, $expected, $actual) {
  if ($expected -eq $actual) {
    Write-Host "  PASS: $label" -ForegroundColor Green
    $script:passed++
  } else {
    Write-Host "  FAIL: $label - expected '$expected', got '$actual'" -ForegroundColor Red
    $script:failed++
  }
}

function New-Home {
  $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("ilk-bootstrap-merge-" + [guid]::NewGuid().ToString("N"))
  New-Item -ItemType Directory -Path $dir -Force | Out-Null
  return $dir
}

function Invoke-Bootstrap($dir) {
  & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $Bootstrap `
    -Home $dir -BaseUrl "https://provider.example.invalid/anthropic" `
    -AuthToken "dummy-token-not-a-secret" -Model "new-model" -Apply *> $null
  return $LASTEXITCODE
}

function Read-Settings($dir) {
  return Get-Content -LiteralPath (Join-Path $dir "settings.json") -Raw -Encoding utf8 | ConvertFrom-Json
}

$homes = @()
try {
  # --- 1-4: an existing file with hooks, theme, flags and stale provider keys
  Write-Host "Test 1-4: merge into an existing settings.json"
  $h = New-Home; $homes += $h
  '{
  "theme": "dark",
  "skipDangerousModePermissionPrompt": true,
  "hooks": { "PreToolUse": [ { "matcher": "Bash", "hooks": [ { "type": "command", "command": "guard.sh --deep" } ] } ] },
  "env": {
    "ANTHROPIC_BASE_URL": "https://old.example.invalid",
    "ANTHROPIC_AUTH_TOKEN": "old-dummy",
    "ANTHROPIC_MODEL": "old-model",
    "ANTHROPIC_DEFAULT_OPUS_MODEL": "old-opus",
    "CLAUDE_CODE_MAX_OUTPUT_TOKENS": "1",
    "KEEP_ME": "yes"
  }
}' | Set-Content -LiteralPath (Join-Path $h "settings.json") -Encoding utf8
  Assert-Eq "bootstrap exits 0" 0 (Invoke-Bootstrap $h)
  $s = Read-Settings $h
  Assert-Eq "theme kept" "dark" $s.theme
  Assert-Eq "permission flag kept" $true $s.skipDangerousModePermissionPrompt
  Assert-Eq "nested hook command kept" "guard.sh --deep" $s.hooks.PreToolUse[0].hooks[0].command
  Assert-Eq "non-provider env key kept" "yes" $s.env.KEEP_ME
  Assert-Eq "stale ANTHROPIC_DEFAULT_OPUS_MODEL gone" $null $s.env.ANTHROPIC_DEFAULT_OPUS_MODEL
  Assert-Eq "stale CLAUDE_CODE_ key gone" $null $s.env.CLAUDE_CODE_MAX_OUTPUT_TOKENS
  Assert-Eq "new base url" "https://provider.example.invalid/anthropic" $s.env.ANTHROPIC_BASE_URL
  Assert-Eq "new model" "new-model" $s.env.ANTHROPIC_MODEL
  Assert-Eq "new token" "dummy-token-not-a-secret" $s.env.ANTHROPIC_AUTH_TOKEN
  $backups = @(Get-ChildItem -LiteralPath $h -Filter "settings.json.pre-ilk-*")
  Assert-Eq "one pre-ilk backup taken" 1 $backups.Count

  # --- 5: an unparseable file is treated as empty, its bytes kept in the backup
  Write-Host "Test 5: unparseable settings.json"
  $h = New-Home; $homes += $h
  "{ not json" | Set-Content -LiteralPath (Join-Path $h "settings.json") -Encoding utf8
  Assert-Eq "bootstrap exits 0" 0 (Invoke-Bootstrap $h)
  $s = Read-Settings $h
  Assert-Eq "provider env written" "new-model" $s.env.ANTHROPIC_MODEL
  $backup = Get-ChildItem -LiteralPath $h -Filter "settings.json.pre-ilk-*" | Select-Object -First 1
  Assert-Eq "backup keeps the old bytes" "{ not json" ((Get-Content -LiteralPath $backup.FullName -Raw).Trim())

  # --- 6: no existing file
  Write-Host "Test 6: no settings.json yet"
  $h = New-Home; $homes += $h
  Assert-Eq "bootstrap exits 0" 0 (Invoke-Bootstrap $h)
  $s = Read-Settings $h
  Assert-Eq "only env at top level" "env" (($s.PSObject.Properties | ForEach-Object { $_.Name }) -join ",")
  Assert-Eq "provider env written" "new-model" $s.env.ANTHROPIC_MODEL
} finally {
  foreach ($h in $homes) { Remove-Item -LiteralPath $h -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Host ""
Write-Host "passed=$passed failed=$failed"
if ($failed -gt 0) { exit 1 }
exit 0
