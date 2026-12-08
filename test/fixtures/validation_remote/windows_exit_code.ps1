param([string]$Wrapper, [string]$Engine, [int]$Report)

function nvidia-smi { 'Mock GPU inventory' }

function Get-FileHash { throw 'Get-FileHash is unavailable in this fixture' }

function Start-Process {
    $process = [pscustomobject]@{ Retained = $false; Exited = $false; Engine = $Engine }
    $process | Add-Member ScriptProperty Handle {
        $this.Retained = $true
        [IntPtr]1
    }
    $process | Add-Member ScriptMethod WaitForExit {
        $this.Exited = $true
        $true
    }
    $process | Add-Member ScriptProperty ExitCode {
        if ($this.Retained -and $this.Exited -and $this.Engine -ne 'missing') {
            [int]$this.Engine
        }
    }
    $process
}

function Invoke-TestReport {
    New-Item -ItemType File -Path 'results/report-ran' | Out-Null
    $global:LASTEXITCODE = $Report
}
Set-Alias -Name '.\bin\llamadart-report.exe' -Value Invoke-TestReport

& $Wrapper -Profile 'tiny-gguf-cpu'
exit $LASTEXITCODE
