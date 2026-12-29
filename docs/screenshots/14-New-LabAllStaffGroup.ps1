#Requires -RunAsAdministrator
<#
    14-New-LabAllStaffGroup.ps1
    Creates the GG_AllStaff group in AD and fills it with every staff account,
    so one synced group can drive Conditional Access and app assignment in the cloud.
    Run on the host in an elevated PowerShell 7 window. Safe to run again.
#>

$ErrorActionPreference = 'Stop'

$GroupName = 'GG_AllStaff'
$GroupsOU  = 'OU=Groups,OU=Huskarls,DC=ad,DC=huskarls,DC=football'
$UsersOU   = 'OU=Users,OU=Huskarls,DC=ad,DC=huskarls,DC=football'
$Expect    = 30

# ---------- Section 1: sign in ----------
$secret = Import-Clixml C:\Lab\secrets\LabAdmin.xml
$pw     = if ($secret -is [pscredential]) { $secret.Password } else { $secret }
$cred   = [pscredential]::new('HUSKARLS\Administrator', $pw)

# ---------- Sections 2 to 4 run on DC01 ----------
$result = Invoke-Command -VMName DC01 -Credential $cred -ScriptBlock {
    param($GroupName, $GroupsOU, $UsersOU)
    $ErrorActionPreference = 'Stop'
    Import-Module ActiveDirectory

    # Section 2: create the group if it is missing
    $created = $false
    if (-not (Get-ADGroup -Filter "Name -eq '$GroupName'")) {
        New-ADGroup -Name $GroupName -SamAccountName $GroupName -GroupScope Global -GroupCategory Security `
            -Path $GroupsOU -Description 'All Huskarls staff. Synced to Entra for Conditional Access and app assignment.'
        $created = $true
    }

    # Section 3: add every staff account that is not a member yet
    $staff   = Get-ADUser -Filter * -SearchBase $UsersOU -SearchScope Subtree
    $current = @(Get-ADGroupMember -Identity $GroupName | Select-Object -ExpandProperty SamAccountName)
    $missing = @($staff | Where-Object { $_.SamAccountName -notin $current })
    if ($missing.Count -gt 0) { Add-ADGroupMember -Identity $GroupName -Members $missing }

    # Section 4: read the result back
    [pscustomobject]@{
        Created = $created
        Added   = $missing.Count
        Members = @(Get-ADGroupMember -Identity $GroupName).Count
        Groups  = Get-ADGroup -Filter "Name -like 'GG_*'" -SearchBase $GroupsOU |
                    Sort-Object Name |
                    ForEach-Object { '{0} ({1})' -f $_.Name, @(Get-ADGroupMember -Identity $_).Count }
    }
} -ArgumentList $GroupName, $GroupsOU, $UsersOU

Write-Host "Group created this run: $($result.Created)   Members added this run: $($result.Added)"
Write-Host 'Global groups in the Groups OU:'
$result.Groups | ForEach-Object { Write-Host "  $_" }

$checks = @(
    [pscustomobject]@{ Check = "$GroupName exists in the Groups OU";  Result = if ($result.Groups -match "^$GroupName ") { 'PASS' } else { 'FAIL' } }
    [pscustomobject]@{ Check = "$GroupName has $Expect members";      Result = if ($result.Members -eq $Expect)          { 'PASS' } else { "FAIL ($($result.Members))" } }
)
$checks | Format-Table -AutoSize

if ($checks.Result -match 'FAIL') { Write-Host 'SOME CHECKS FAILED' -ForegroundColor Red }
else                              { Write-Host 'ALL PASS' -ForegroundColor Green }
