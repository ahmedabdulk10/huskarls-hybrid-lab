#Requires -RunAsAdministrator
<#
  06-New-LabDirectory.ps1
  Copies New-LabStructure.ps1, New-LabUsers.ps1 and users.csv to DC01,
  runs them there, then verifies OUs, groups, users, managers and replication.
  Safe to run twice.
#>

# ---- Section 1: Settings ----
$ErrorActionPreference = 'Stop'
$Files      = 'New-LabStructure.ps1', 'New-LabUsers.ps1', 'users.csv' | ForEach-Object { Join-Path $PSScriptRoot $_ }
$LocalCred  = Import-Clixml 'C:\Lab\secrets\LabAdmin.xml'
$DomainCred = [pscredential]::new('HUSKARLS\Administrator', $LocalCred.Password)
$CsvCount   = @(Import-Csv (Join-Path $PSScriptRoot 'users.csv')).Count

# ---- Section 2: Copy the scripts into DC01 ----
$session = New-PSSession -VMName 'DC01' -Credential $DomainCred
Invoke-Command -Session $session -ScriptBlock { New-Item -ItemType Directory -Path C:\LabScripts -Force | Out-Null }
Copy-Item -Path $Files -Destination C:\LabScripts -ToSession $session -Force

# ---- Section 3: Run them on DC01 ----
Invoke-Command -Session $session -ArgumentList $LocalCred.Password -ScriptBlock {
    param($Password)
    & C:\LabScripts\New-LabStructure.ps1
    & C:\LabScripts\New-LabUsers.ps1 -Password $Password

    # Tidy up: move the DHCP service account from script 5 into its OU
    $svc    = Get-ADUser 'svc-dhcpdns'
    $target = "OU=Service Accounts,OU=Huskarls,$((Get-ADDomain).DistinguishedName)"
    if ($svc.DistinguishedName -notlike "*$target") { $svc | Move-ADObject -TargetPath $target }
}

# ---- Section 4: Verify ----
$c = Invoke-Command -Session $session -ScriptBlock {
    $root  = "OU=Huskarls,$((Get-ADDomain).DistinguishedName)"
    $users = Get-ADUser -Filter * -SearchBase "OU=Users,$root" -Properties Manager
    repadmin /syncall /AdeP | Out-Null
    Start-Sleep -Seconds 10
    [pscustomobject]@{
        OUs        = @(Get-ADOrganizationalUnit -Filter * -SearchBase $root).Count
        Groups     = @(Get-ADGroup -Filter * -SearchBase "OU=Groups,$root").Count
        Users      = @($users).Count
        Managers   = @($users | Where-Object Manager).Count
        InGroups   = (Get-ADGroup -Filter "Name -like 'GG_*'" | ForEach-Object { @(Get-ADGroupMember $_).Count } | Measure-Object -Sum).Sum
        MedicalDL  = (Get-ADGroupMember 'DL_Medical_RW').Name -join ','
        TeamShared = @(Get-ADGroupMember 'DL_TeamShared_RW').Count
        OnDC02     = @(Get-ADUser -Filter * -SearchBase "OU=Users,$root" -Server 'DC02').Count
    }
}
Remove-PSSession $session

$checks = [ordered]@{
    '12 OUs under Huskarls'                 = $c.OUs -eq 12
    '15 groups (5 GG, 10 DL)'               = $c.Groups -eq 15
    "$CsvCount users created"               = $c.Users -eq $CsvCount
    'Every user is in a department group'   = $c.InGroups -eq $CsvCount
    'Managers set (everyone but president)' = $c.Managers -eq ($CsvCount - 1)
    'DL_Medical_RW holds only GG_Medical'   = $c.MedicalDL -eq 'GG_Medical'
    'DL_TeamShared_RW holds all 5 GGs'      = $c.TeamShared -eq 5
    'Users replicated to DC02'              = $c.OnDC02 -eq $CsvCount
}
$checks.GetEnumerator() | ForEach-Object {
    $r = if ($_.Value) { 'PASS' } else { 'FAIL' }
    Write-Host ("{0,-4}  {1}" -f $r, $_.Key) -ForegroundColor $(if ($_.Value) { 'Green' } else { 'Red' })
}

if ($checks.Values -notcontains $false) {
    foreach ($vm in 'DC01', 'DC02') {
        if (-not (Get-VMSnapshot -VMName $vm -Name '06 Users and groups' -ErrorAction SilentlyContinue)) {
            Checkpoint-VM -Name $vm -SnapshotName '06 Users and groups'
        }
    }
    Write-Host "ALL PASS. Checkpoint '06 Users and groups' taken on DC01 and DC02." -ForegroundColor Green
}
