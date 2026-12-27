#Requires -RunAsAdministrator
<#
    13-Set-LabUpnSuffix.ps1
    Adds huskarls.football as a UPN suffix in the forest and switches the
    staff accounts to it, so they match the verified domain in Entra.
    Run on the host in an elevated PowerShell 7 window. Safe to run again.
#>

$ErrorActionPreference = 'Stop'

$Suffix  = 'huskarls.football'
$UsersOU = 'OU=Users,OU=Huskarls,DC=ad,DC=huskarls,DC=football'
$Expect  = 30

# ---------- Section 1: sign in ----------
$secret = Import-Clixml C:\Lab\secrets\LabAdmin.xml
$pw     = if ($secret -is [pscredential]) { $secret.Password } else { $secret }
$cred   = [pscredential]::new('HUSKARLS\Administrator', $pw)

# ---------- Sections 2 to 4 run on DC01 ----------
$result = Invoke-Command -VMName DC01 -Credential $cred -ScriptBlock {
    param($Suffix, $UsersOU)
    $ErrorActionPreference = 'Stop'
    Import-Module ActiveDirectory

    # Section 2: add the suffix to the forest if it is missing
    $added = $false
    if ((Get-ADForest).UPNSuffixes -notcontains $Suffix) {
        Set-ADForest -Identity (Get-ADForest) -UPNSuffixes @{ Add = $Suffix }
        $added = $true
    }

    # Section 3: switch each staff account to the new suffix
    $changed = 0
    foreach ($u in Get-ADUser -Filter * -SearchBase $UsersOU -SearchScope Subtree) {
        $want = '{0}@{1}' -f $u.SamAccountName, $Suffix
        if ($u.UserPrincipalName -ne $want) {
            Set-ADUser -Identity $u -UserPrincipalName $want
            $changed++
        }
    }

    # Section 4: read the result back
    $all = Get-ADUser -Filter * -SearchBase $UsersOU -SearchScope Subtree
    [pscustomobject]@{
        SuffixAdded   = $added
        Changed       = $changed
        SuffixPresent = (Get-ADForest).UPNSuffixes -contains $Suffix
        OnNew         = @($all | Where-Object UserPrincipalName -like "*@$Suffix").Count
        OnOld         = @($all | Where-Object UserPrincipalName -notlike "*@$Suffix").Count
        Sample        = ($all | Sort-Object SamAccountName | Select-Object -First 3 -ExpandProperty UserPrincipalName) -join ', '
    }
} -ArgumentList $Suffix, $UsersOU

Write-Host "Suffix added this run: $($result.SuffixAdded)   Users changed this run: $($result.Changed)"
Write-Host "Sample: $($result.Sample)"

$checks = @(
    [pscustomobject]@{ Check = "UPN suffix $Suffix exists in the forest"; Result = if ($result.SuffixPresent)       { 'PASS' } else { 'FAIL' } }
    [pscustomobject]@{ Check = "$Expect staff accounts use the new suffix"; Result = if ($result.OnNew -eq $Expect) { 'PASS' } else { "FAIL ($($result.OnNew))" } }
    [pscustomobject]@{ Check = 'No staff accounts left on the old suffix';  Result = if ($result.OnOld -eq 0)       { 'PASS' } else { "FAIL ($($result.OnOld))" } }
)
$checks | Format-Table -AutoSize

if ($checks.Result -match 'FAIL') { Write-Host 'SOME CHECKS FAILED' -ForegroundColor Red }
else                              { Write-Host 'ALL PASS' -ForegroundColor Green }
