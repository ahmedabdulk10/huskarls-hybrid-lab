#Requires -RunAsAdministrator
<#
  12-Remove-LabUnattend.ps1
  Hardening: deletes the unattended setup answer file from every VM and verifies it is gone.
  The answer file was only needed for first boot, and it can hold the setup admin password.
  Safe to run twice.
#>

# ---- Section 1: Settings ----
$ErrorActionPreference = 'Stop'
$Password   = (Import-Clixml 'C:\Lab\secrets\LabAdmin.xml').Password
$DomainCred = [pscredential]::new('HUSKARLS\Administrator', $Password)

# Every place Windows Setup reads or keeps an answer file
$Paths = 'C:\Windows\Panther\unattend.xml',
         'C:\Windows\Panther\Unattend\unattend.xml',
         'C:\Windows\System32\Sysprep\unattend.xml'

# ---- Section 2: On each VM, inspect the file, delete it, and confirm it is gone ----
$Results = foreach ($vm in 'DC01', 'DC02', 'FS01', 'CL01') {
    $r = Invoke-Command -VMName $vm -Credential $DomainCred -ArgumentList (, $Paths) -ScriptBlock {
        param($Paths)
        $found    = @($Paths | Where-Object { Test-Path $_ })
        $readable = $false
        foreach ($file in $found) {
            # After setup, Windows normally swaps each password for the text *SENSITIVE*DATA*DELETED*.
            # Check whether any password value was left readable (the value itself is never printed).
            $values = [regex]::Matches((Get-Content $file -Raw), '<Value>(.*?)</Value>')
            if ($values | Where-Object { $_.Groups[1].Value -ne '*SENSITIVE*DATA*DELETED*' }) { $readable = $true }
            Remove-Item -Path $file -Force
        }
        [pscustomobject]@{
            Found    = $found.Count
            Readable = $readable
            Left     = @($Paths | Where-Object { Test-Path $_ }).Count
        }
    }
    [pscustomobject]@{
        VM                    = $vm
        'Files found'         = $r.Found
        'Password was readable' = if ($r.Found -eq 0) { 'n/a' } elseif ($r.Readable) { 'YES' } else { 'no' }
        'Files left'          = $r.Left
        Result                = if ($r.Left -eq 0) { 'PASS' } else { 'FAIL' }
    }
}

# ---- Section 3: Report ----
$Results | Format-Table -AutoSize
if ($Results.Result -notcontains 'FAIL') { Write-Host 'ALL PASS: no answer files remain on any VM' -ForegroundColor Green }
else                                     { Write-Host 'An answer file could not be removed. Check the table.' -ForegroundColor Red }
