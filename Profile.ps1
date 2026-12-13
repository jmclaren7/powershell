# Custom functions for my PowerShell profile.
# Instead of pasting them into the profile script itself, keep this file in a
# repo and dot-source it from $PROFILE if it exists:
# $f = "$HOME\GitHub\powershell\Profile.ps1"; if (Test-Path $f) { . $f } else { Write-Warning "Missing custom profile script: $f" }

<#
.SYNOPSIS
Starts the Claude desktop app with its own user data folder, so several
accounts can run side by side.
.EXAMPLE
Start-ClaudeGUI
Uses %APPDATA%\Claude.
.EXAMPLE
Start-ClaudeGUI Account2
Uses %APPDATA%\Claude-Account2.
#>
function Start-ClaudeGUI {
    # No param block on purpose. A declared parameter would make PowerShell
    # prefix-match pass-through arguments against it instead of handing
    # them to Claude.
    $claudeArgs = @($args)
    $profileSuffix = $null
    if ($claudeArgs.Count -gt 0 -and "$($claudeArgs[0])" -notmatch '^-') {
        $profileSuffix = "$($claudeArgs[0])"
        $claudeArgs = @($claudeArgs | Select-Object -Skip 1)
    }

    if ($profileSuffix -in @('help', '?') -or (-not $profileSuffix -and $claudeArgs.Count -gt 0 -and $claudeArgs[0] -in @('-h', '-help', '--help'))) {
        Write-Host 'Usage: Start-ClaudeGUI [profile-suffix] [claude-args...]'
        Write-Host '  Omit the profile suffix to use the default Claude profile.'
        Write-Host '  Pass a profile suffix (e.g. Account2 for Claude-Account2).'
        return
    }

    if (-not $profileSuffix) {
        $profileName = 'Claude'
    }
    else {
        if ($profileSuffix.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0 -or $profileSuffix -match '[. ]$') {
            throw "Invalid Claude profile suffix: '$profileSuffix'."
        }
        $profileName = "Claude-$profileSuffix"
    }

    $profileDir = Join-Path $env:APPDATA $profileName
    if (-not (Test-Path -LiteralPath $profileDir -PathType Container -ErrorAction Stop)) {
        if (Test-Path -LiteralPath $profileDir -ErrorAction Stop) {
            throw "Claude profile path '$profileDir' exists but is not a directory."
        }
        if ((Read-Host "Claude profile folder '$profileDir' does not exist. Create it? [y/N]") -notmatch '^\s*y(es)?\s*$') {
            Write-Host 'Claude launch canceled.'
            return
        }
        New-Item -Path $env:APPDATA -Name $profileName -ItemType Directory -ErrorAction Stop | Out-Null
    }

    # Packaged (MSIX) install. Ask Windows where it lives rather than globbing
    # WindowsApps, which a standard user cannot list. Two versions can be
    # registered during an update, so take the highest one.
    $package = Get-AppxPackage -Name Claude -ErrorAction SilentlyContinue |
        Sort-Object { [version]$_.Version } |
        Select-Object -Last 1
    $claudeExe = if ($package) { Join-Path $package.InstallLocation 'app\claude.exe' }
    if (-not $claudeExe -or -not (Test-Path -LiteralPath $claudeExe -PathType Leaf)) {
        throw 'Claude desktop app (packaged install) not found.'
    }

    $arguments = @("--user-data-dir=`"$profileDir`"")
    foreach ($argument in $claudeArgs) {
        $arguments += if ("$argument" -match '\s') { "`"$argument`"" } else { "$argument" }
    }

    # Ask Explorer (the desktop shell window) to start the app, so it runs
    # unelevated and detached from this console even if this shell is elevated.
    $shellWindows = (New-Object -ComObject Shell.Application).Windows()
    $desktopHandle = 0
    $shell = $shellWindows.FindWindowSW(0, 0, 8, [ref]$desktopHandle, 1).Document.Application
    $shell.ShellExecute($claudeExe, ($arguments -join ' '), '', 'open', 1)
}

<#
.SYNOPSIS
Saves the OpenRouter API key that Start-ClaudeCLI uses for provider/model
launches. The key is encrypted with DPAPI for the current Windows user.
#>
function Set-OpenRouterApiKey {
    $apiKey = Read-Host 'OpenRouter API key for Claude' -AsSecureString
    if ($apiKey.Length -eq 0) {
        throw 'No API key entered. The saved key was not changed.'
    }

    $secretDir = Join-Path $env:LOCALAPPDATA 'PowerShell\Secrets'
    New-Item -ItemType Directory -Path $secretDir -Force -ErrorAction Stop | Out-Null
    $apiKey | ConvertFrom-SecureString -ErrorAction Stop |
        Set-Content -LiteralPath (Join-Path $secretDir 'anthropic-api-key.dpapi') -NoNewline -ErrorAction Stop
    Write-Host 'API key saved. Start-ClaudeCLI will use it the next time it starts a provider/model session.'
}

<#
.SYNOPSIS
Starts Claude Code with a named config profile, or against an OpenRouter
model. Anything after the first argument is passed through to claude.
.EXAMPLE
Start-ClaudeCLI
Uses ~\.claude.
.EXAMPLE
Start-ClaudeCLI work --resume
Uses ~\.claude-work and passes --resume to claude.
.EXAMPLE
Start-ClaudeCLI moonshotai/kimi-k3.1-pro
Uses ~\.claude-custom and routes requests to that model on OpenRouter.
#>
function Start-ClaudeCLI {
    # No param block on purpose. A declared parameter would make PowerShell
    # prefix-match claude arguments such as -c or -p against it instead of
    # passing them through.
    $claudeArgs = @($args)
    $target = $null
    if ($claudeArgs.Count -gt 0 -and "$($claudeArgs[0])" -notmatch '^-') {
        $target = "$($claudeArgs[0])"
        $claudeArgs = @($claudeArgs | Select-Object -Skip 1)
    }

    if ($target -in @('help', '?') -or (-not $target -and $claudeArgs.Count -gt 0 -and $claudeArgs[0] -in @('-h', '-help', '--help'))) {
        Write-Host 'Usage: Start-ClaudeCLI [profile-suffix | provider/model] [claude-args...]'
        Write-Host '  Omit the first argument to use the default .claude profile.'
        Write-Host '  Pass a profile suffix (e.g. work for .claude-work) or a model containing "/".'
        Write-Host 'Popular models:'
        Write-Host '  moonshotai/kimi-k3.1-pro'
        Write-Host '  z-ai/glm-5.3-flash'
        Write-Host '  google/gemini-4-neon'
        Write-Host '  xiaomi/mimo-v2.6-pro'
        return
    }

    # Every variable this function sets for claude. Each launch starts from a
    # clean slate for these and puts the caller's values back afterwards, so
    # the API key never outlives the claude process in this session.
    $managedNames = @(
        'CLAUDE_CONFIG_DIR', 'ANTHROPIC_BASE_URL', 'ANTHROPIC_API_KEY', 'ANTHROPIC_AUTH_TOKEN',
        'ANTHROPIC_MODEL', 'ANTHROPIC_DEFAULT_SONNET_MODEL', 'CLAUDE_CODE_ENABLE_GATEWAY_MODEL_DISCOVERY',
        'CLAUDE_CODE_AUTO_COMPACT_WINDOW', 'CLAUDE_CODE_MAX_CONTEXT_TOKENS'
    )
    $launchEnvironment = @{}

    if ($target -notmatch '/') {
        # Profile launch: ~\.claude or ~\.claude-<suffix>
        if (-not $target) {
            $profileName = '.claude'
        }
        else {
            if ($target.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0 -or $target -match '[. ]$') {
                throw "Invalid Claude profile suffix: '$target'."
            }
            $profileName = ".claude-$target"
        }

        $profileDir = Join-Path $env:USERPROFILE $profileName
        if (-not (Test-Path -LiteralPath $profileDir -PathType Container -ErrorAction Stop)) {
            if (Test-Path -LiteralPath $profileDir -ErrorAction Stop) {
                throw "Claude profile path '$profileDir' exists but is not a directory."
            }
            if ((Read-Host "Claude profile folder '$profileDir' does not exist. Create it? [y/N]") -notmatch '^\s*y(es)?\s*$') {
                Write-Host 'Claude launch canceled.'
                return
            }
            New-Item -Path $env:USERPROFILE -Name $profileName -ItemType Directory -ErrorAction Stop | Out-Null
        }

        $launchEnvironment['CLAUDE_CONFIG_DIR'] = $profileDir
    }
    else {
        # Model launch: provider/model through OpenRouter
        $keyFile = Join-Path $env:LOCALAPPDATA 'PowerShell\Secrets\anthropic-api-key.dpapi'
        if (-not (Test-Path -LiteralPath $keyFile -PathType Leaf)) {
            throw 'No saved API key. Run Set-OpenRouterApiKey first.'
        }
        $secureKey = (Get-Content -LiteralPath $keyFile -Raw -ErrorAction Stop).Trim() |
            ConvertTo-SecureString -ErrorAction Stop

        $launchEnvironment['ANTHROPIC_API_KEY'] = [Net.NetworkCredential]::new('', $secureKey).Password
        $launchEnvironment['ANTHROPIC_BASE_URL'] = 'https://openrouter.ai/api'
        $launchEnvironment['CLAUDE_CONFIG_DIR'] = Join-Path $env:USERPROFILE '.claude-custom'
        $launchEnvironment['ANTHROPIC_MODEL'] = $target
        $launchEnvironment['ANTHROPIC_DEFAULT_SONNET_MODEL'] = $target
        $launchEnvironment['CLAUDE_CODE_ENABLE_GATEWAY_MODEL_DISCOVERY'] = '1'
        $launchEnvironment['CLAUDE_CODE_AUTO_COMPACT_WINDOW'] = '500000'
        $launchEnvironment['CLAUDE_CODE_MAX_CONTEXT_TOKENS'] = '600000'
    }

    $savedEnvironment = @{}
    foreach ($name in $managedNames) {
        $savedEnvironment[$name] = [Environment]::GetEnvironmentVariable($name)
    }

    try {
        foreach ($name in $managedNames) {
            Set-Item -LiteralPath "Env:$name" -Value $launchEnvironment[$name] -ErrorAction Stop
        }
        claude --allow-dangerously-skip-permissions @claudeArgs
    }
    finally {
        foreach ($name in $managedNames) {
            Set-Item -LiteralPath "Env:$name" -Value $savedEnvironment[$name] -ErrorAction Stop
        }
    }
}
