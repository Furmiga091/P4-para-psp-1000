<#
.SYNOPSIS
  Experimento "PSP-1000" para o port Persona 4 PSP (pacote b829 do Prepare P4).

.DESCRIPTION
  Altera 5 arquivos dentro da pasta "source" do pacote do Prepare P4 e atualiza os
  hashes em prepare.json (o Prepare P4 recusa arquivos de source cujo hash nao bate).

  O que muda:
    port/main.c          - nao sai mais no boot quando a particao e de 24 MB (PSP-1000);
                           reserva do heap 2560 KB -> 0; area livre fora do heap 2048 -> 1024 KB
    port/rwsky.c         - buffer de vertices 124K -> 48K (economiza ~1,8 MB de .bss)
    tools/psp_make_data.py - endereco da imagem de dados 0x08F5DA00 -> 0x08D9DA00 (-1,75 MB),
                           para o heap ganhar o espaco que o buffer de vertices liberou
    port/arena.h         - arena de caches 8192 KB -> 3072 KB

  O numero do build (b829) NAO muda, de proposito: o Prepare P4 confere esse numero.

.USAGE
  Rode dentro da pasta onde esta o "Prepare P4.exe":
    powershell -ExecutionPolicy Bypass -File .\Apply-P4-1000-Experiment.ps1
  Ou indique a pasta:
    powershell -ExecutionPolicy Bypass -File .\Apply-P4-1000-Experiment.ps1 -Bundle "D:\P4-PSP-b829-windows-x64"
  Para desfazer:
    powershell -ExecutionPolicy Bypass -File .\Apply-P4-1000-Experiment.ps1 -Undo
#>
param(
    [string]$Bundle = (Get-Location).Path,
    [switch]$Undo
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$Bundle = (Resolve-Path -LiteralPath $Bundle).Path
$config = Join-Path $Bundle 'prepare.json'
$source = Join-Path $Bundle 'source'
$backup = Join-Path $Bundle 'p4_1000_backup'
if (-not (Test-Path -LiteralPath $config) -or -not (Test-Path -LiteralPath $source)) {
    throw "Nao achei prepare.json e a pasta 'source' em '$Bundle'. Rode o script na pasta do Prepare P4.exe ou use -Bundle."
}

$utf8 = New-Object System.Text.UTF8Encoding($false)
$files = @('port/main.c', 'port/rwsky.c', 'port/arena.h', 'tools/psp_make_data.py')

function Get-Sha([string]$path) { (Get-FileHash -Algorithm SHA256 -LiteralPath $path).Hash.ToLowerInvariant() }

function Set-ManifestHash([string]$json, [string]$name, [string]$hash) {
    $pattern = '("' + [regex]::Escape($name) + '"\s*:\s*")[0-9a-fA-F]{64}(")'
    if ([regex]::Matches($json, $pattern).Count -ne 1) {
        throw "prepare.json nao tem exatamente uma entrada de hash para '$name'. Este nao parece ser o pacote b829."
    }
    return [regex]::Replace($json, $pattern, [System.Text.RegularExpressions.MatchEvaluator] { param($m) $m.Groups[1].Value + $hash + $m.Groups[2].Value })
}

# ---------------------------------------------------------------- desfazer
if ($Undo) {
    if (-not (Test-Path -LiteralPath $backup)) { throw "Nao ha backup em '$backup': nada para desfazer." }
    foreach ($rel in $files) {
        Copy-Item -LiteralPath (Join-Path $backup ($rel -replace '/', '__')) -Destination (Join-Path $source $rel) -Force
    }
    Copy-Item -LiteralPath (Join-Path $backup 'prepare.json') -Destination $config -Force
    Remove-Item -LiteralPath $backup -Recurse -Force
    Write-Host 'Pacote restaurado ao original.' -ForegroundColor Green
    return
}

if (Test-Path -LiteralPath $backup) {
    throw "O experimento ja foi aplicado (existe '$backup'). Use -Undo para voltar ao original antes de aplicar de novo."
}

# ---------------------------------------------------------------- edicoes (tudo em memoria primeiro)
# Cada edicao: arquivo, regex, texto novo. O regex tem que casar EXATAMENTE uma vez.
$edits = @(
    @{ File = 'port/main.c'
       Pattern = [regex]::Escape('PSP_HEAP_THRESHOLD_SIZE_KB(2048);')
       New = 'PSP_HEAP_THRESHOLD_SIZE_KB(1024); /* P4-1000 experiment: 2048 -> 1024 */' },
    @{ File = 'port/main.c'
       Pattern = [regex]::Escape('int p4_heap_reserve_kb = 2560;')
       New = 'int p4_heap_reserve_kb = 0; /* P4-1000 experiment: 2560 -> 0 */' },
    @{ File = 'port/main.c'
       # o bloco inteiro "if (stack < 0x0A000000u) { ... exit ... }" (fecha na primeira chave com 4 espacos)
       Pattern = '    if \(stack < 0x0A000000u\) \{[^\r\n]*\r?\n(?:        [^\r\n]*\r?\n)+    \}'
       New = "    if (stack < 0x0A000000u) { /* P4-1000 experiment: the 24 MB partition is expected here, keep going */`n        p4_log(`"P4 EXPERIMENT: 24 MB partition (PSP-1000 layout), continuing. stack=%x`\n`", stack);`n    }" },
    @{ File = 'port/rwsky.c'
       Pattern = [regex]::Escape('POOL_VERTICES = 124 * 1024')
       New = 'POOL_VERTICES = 48 * 1024' },
    @{ File = 'port/arena.h'
       Pattern = [regex]::Escape('int p4_arena_kb = 8192;')
       New = 'int p4_arena_kb = 3072; /* P4-1000 experiment: 8192 -> 3072 */' },
    @{ File = 'tools/psp_make_data.py'
       Pattern = [regex]::Escape('PSP_IMAGE = 0x08F5DA00')
       New = 'PSP_IMAGE = 0x08D9DA00  # P4-1000 experiment: 0x08F5DA00 - 0x1C0000 (vertex pool 124K -> 48K frees 1824 KB of .bss)' }
)

$texts = @{}
foreach ($rel in $files) { $texts[$rel] = [System.IO.File]::ReadAllText((Join-Path $source $rel), $utf8) }

foreach ($e in $edits) {
    $found = [regex]::Matches($texts[$e.File], $e.Pattern).Count
    if ($found -ne 1) {
        throw "Em '$($e.File)' o trecho esperado apareceu $found vez(es) (esperado: 1). Este nao parece ser o pacote b829; nada foi alterado."
    }
    $newText = $e.New
    $texts[$e.File] = [regex]::Replace($texts[$e.File], $e.Pattern, [System.Text.RegularExpressions.MatchEvaluator] { param($m) $newText })
}

# ---------------------------------------------------------------- grava (com backup) e atualiza os hashes
New-Item -ItemType Directory -Path $backup | Out-Null
Copy-Item -LiteralPath $config -Destination (Join-Path $backup 'prepare.json')
foreach ($rel in $files) { Copy-Item -LiteralPath (Join-Path $source $rel) -Destination (Join-Path $backup ($rel -replace '/', '__')) }

$json = [System.IO.File]::ReadAllText($config, $utf8)
foreach ($rel in $files) {
    $path = Join-Path $source $rel
    [System.IO.File]::WriteAllText($path, $texts[$rel], $utf8)
    $json = Set-ManifestHash $json $rel (Get-Sha $path)
}
[System.IO.File]::WriteAllText($config, $json, $utf8)

Write-Host ''
Write-Host 'Experimento PSP-1000 aplicado.' -ForegroundColor Green
Write-Host 'Arquivos alterados: port/main.c, port/rwsky.c, port/arena.h, tools/psp_make_data.py, prepare.json'
Write-Host "Backup para desfazer: $backup  (use -Undo)"
Write-Host ''
Write-Host 'Proximos passos:' -ForegroundColor Cyan
Write-Host ' 1. Abra o Prepare P4.exe, use uma pasta de SAIDA NOVA e marque "Build EBOOT only".'
Write-Host ' 2. Copie os arquivos gerados (EBOOT.PBP, p4data.bin, p4str.bin, p4strips.bin, p4clut.bin,'
Write-Host '    p4static.bin, p4sprite.bin) para a pasta P4 do PPSSPP, por cima.'
Write-Host ' 3. Crie um arquivo vazio chamado NOSOUND nessa mesma pasta P4 (desliga o audio).'
Write-Host ' 4. No PPSSPP: Configuracoes > Sistema > Modelo do PSP = PSP-1000. Rode o jogo.'
Write-Host ' 5. Me mande o p4.log (e o p4crash.txt, se existir) da pasta P4.'
