<#
Takes SimulationCraft's newest nightly for Windows, tries it, and puts simc.exe here as a release that can be downloaded without an account.
Run by .github/workflows/nightly.yml. With -DryRun it stops before anything is released.
#>
param([switch]$DryRun)
$ErrorActionPreference = 'Stop'
$from = 'simulationcraft/simc-publish'

function Invoke-Gh {
  $told = gh @args
  if ($LASTEXITCODE -ne 0) { throw "gh $($args -join ' ') went wrong" }
  $told
}

# The newest usable file. The run itself may be marked as failed: the Windows file is often fine anyway.
# Pull requests from strangers can leave files under the same name, so only those from the project's own branch count
$found = (Invoke-Gh api "repos/$from/actions/artifacts?per_page=100" | ConvertFrom-Json -DateKind String).artifacts |
  Where-Object { $_.name -like 'simc-nightly-win64-*' -and -not $_.expired -and $_.workflow_run.head_branch -eq 'master' -and $_.workflow_run.head_repository_id -eq $_.workflow_run.repository_id } |
  Sort-Object created_at -Descending | Select-Object -First 1
if (-not $found) { throw 'There is no nightly for Windows' }
$tag = "nightly-$($found.id)"
Write-Host "Newest: $($found.name), $($found.created_at), $tag"
if (-not $DryRun -and (Invoke-Gh release list --limit 100 --json tagName --jq '.[].tagName') -contains $tag) {
  Write-Host 'Already here'
  return
}

$work = Join-Path ([IO.Path]::GetTempPath()) "simc-$($found.id)"
Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
$null = New-Item -ItemType Directory (Join-Path $work 'out')
$zip = Join-Path $work 'nightly.zip'
$key = if ($env:SIMC_TOKEN) { $env:SIMC_TOKEN } elseif ($env:GH_TOKEN) { $env:GH_TOKEN } else { gh auth token }
Invoke-WebRequest "https://api.github.com/repos/$from/actions/artifacts/$($found.id)/zip" -Headers @{ Authorization = "Bearer $key"; 'X-GitHub-Api-Version' = '2022-11-28' } -OutFile $zip
if ("sha256:$((Get-FileHash $zip).Hash)" -ne $found.digest) { throw 'The download is not the file GitHub has' }

Expand-Archive $zip (Join-Path $work 'in')
$archive = Get-ChildItem (Join-Path $work 'in') -Filter *.7z | Select-Object -First 1
& "$env:SystemRoot\System32\tar.exe" -xf $archive.FullName -C (Join-Path $work 'in') '*/simc.exe' '*/COPYING' '*/LICENSE*'
if ($LASTEXITCODE -ne 0) { throw 'It could not be unpacked' }
$exe = Get-ChildItem (Join-Path $work 'in') -Recurse -Filter simc.exe | Select-Object -First 1

$told = & $exe.FullName 'mage=test' 'spec=arcane' 'iterations=1' 'threads=1' | Out-String
if ($LASTEXITCODE -ne 0 -or $told -notmatch 'DPS=') { throw "It doesn't work: $told" }
Write-Host 'It works'

# simc-1210.01.75d9aed-win64: the version, and the commit it was built from
if ($exe.Directory.Name -notmatch '^simc-(?<version>[\d.]+)\.(?<commit>[0-9a-f]{7,40})-win64$') { throw "Unknown name: $($exe.Directory.Name)" }
$version, $commit = $Matches.version, $Matches.commit
$source = "https://github.com/simulationcraft/simc/tree/$commit"
"simc.exe is SimulationCraft $version, unchanged, as built by its own project: https://github.com/$from`nIts source code: $source`nIts license is in COPYING, and those of what it uses in the LICENSE files." | Set-Content (Join-Path $exe.Directory 'SOURCE.txt')
$out = Join-Path $work 'out/simc-win64.zip'
Compress-Archive (Get-ChildItem $exe.Directory -File) $out -CompressionLevel Optimal
$info = Join-Path $work 'out/build.json'
[ordered]@{
  id = $found.id; builtAt = $found.created_at; version = $version; commit = $commit; tag = $tag
  file = 'simc-win64.zip'; size = (Get-Item $out).Length; sha256 = (Get-FileHash $out).Hash.ToLowerInvariant()
} | ConvertTo-Json | Set-Content $info
Get-Content $info | Write-Host
if ($DryRun) { Write-Host "Would release $out"; return }

Invoke-Gh release create $tag $out $info --title "SimulationCraft $version, $($found.created_at.Substring(0, 10))" --latest `
  --notes "``simc.exe`` from SimulationCraft's own nightly build, unchanged. Source code: $source. License: GPL-3.0, see ``COPYING`` in the file."

# A few are enough: they are only here to be fetched, and the project has the rest
$old = Invoke-Gh release list --limit 100 --json 'tagName,createdAt' --jq 'sort_by(.createdAt) | reverse | .[7:][].tagName'
foreach ($one in $old | Where-Object { $_ }) { Invoke-Gh release delete $one --yes --cleanup-tag }

# Which build is the newest is also kept in the repository. GitHub stops the job when nothing has happened there for 60 days
$body = @{ message = "SimulationCraft $version, $commit"; content = [Convert]::ToBase64String([IO.File]::ReadAllBytes($info)); branch = 'main' }
$last = gh api "repos/$env:GITHUB_REPOSITORY/contents/build.json" --jq .sha 2>$null
if ($LASTEXITCODE -eq 0 -and $last) { $body.sha = $last }
$put = Join-Path $work 'put.json'
$body | ConvertTo-Json | Set-Content $put
$null = Invoke-Gh api -X PUT "repos/$env:GITHUB_REPOSITORY/contents/build.json" --input $put
Write-Host "Released $tag"
