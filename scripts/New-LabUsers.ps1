#Requires -Modules ActiveDirectory
<#
  New-LabUsers.ps1
  Creates users from a CSV, puts each one in the department OU and
  department global group, then sets managers.
  Run on a domain controller after New-LabStructure.ps1. Safe to run twice.
#>
param(
    [string]$CsvPath = "$PSScriptRoot\users.csv",
    [Parameter(Mandatory)][securestring]$Password
)
$ErrorActionPreference = 'Stop'

# ---- Section 1: Settings ----
$Domain  = Get-ADDomain
$UsersOU = "OU=Users,OU=Huskarls,$($Domain.DistinguishedName)"
$Users   = Import-Csv -Path $CsvPath

# ---- Section 2: Create each user ----
foreach ($u in $Users) {
    if (Get-ADUser -Filter "SamAccountName -eq '$($u.SamAccountName)'") { continue }

    New-ADUser -Name "$($u.FirstName) $($u.LastName)" `
        -GivenName $u.FirstName -Surname $u.LastName -DisplayName "$($u.FirstName) $($u.LastName)" `
        -SamAccountName $u.SamAccountName -UserPrincipalName "$($u.SamAccountName)@$($Domain.DNSRoot)" `
        -Path "OU=$($u.Department),$UsersOU" `
        -Department $u.Department -Title $u.Title -Company 'NorthVillage Huskarls' `
        -AccountPassword $Password -Enabled $true

    Add-ADGroupMember -Identity "GG_$($u.Department -replace ' ', '')" -Members $u.SamAccountName
    Write-Host "Created $($u.SamAccountName) ($($u.Department), $($u.Title))"
}

# ---- Section 3: Set managers (second pass, so every manager already exists) ----
foreach ($u in $Users | Where-Object Manager) {
    Set-ADUser -Identity $u.SamAccountName -Manager $u.Manager
}

Write-Host "Users ready: $($Users.Count) in the CSV" -ForegroundColor Green
