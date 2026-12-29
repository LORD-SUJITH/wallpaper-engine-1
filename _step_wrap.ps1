param($scriptPath, $repoPath)
Set-Location $repoPath
function __skip { $global:LASTEXITCODE = 0 }
& $scriptPath
