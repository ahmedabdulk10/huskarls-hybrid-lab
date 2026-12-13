#Requires -Modules ActiveDirectory
<#
  New-LabStructure.ps1
  Creates the Huskarls OU tree and the security groups (AGDLP layout).
  Run on a domain controller. Safe to run twice.
#>
$ErrorActionPreference = 'Stop'

# ---- Section 1: Settings ----
$DomainDN    = (Get-ADDomain).DistinguishedName
$RootOU      = "OU=Huskarls,$DomainDN"
$UsersOU     = "OU=Users,$RootOU"
$GroupsOU    = "OU=Groups,$RootOU"
$Departments = 'Front Office', 'Football Ops', 'Coaching', 'Scouting', 'Medical'
$Shares      = 'FootballOps', 'Medical', 'Scouting', 'Coaching', 'TeamShared'

# ---- Section 2: Small helpers that check before they create ----
function New-LabOU ($Name, $Path) {
    if (-not (Get-ADOrganizationalUnit -Filter "Name -eq '$Name'" -SearchBase $Path -SearchScope OneLevel)) {
        New-ADOrganizationalUnit -Name $Name -Path $Path
        Write-Host "Created OU $Name"
    }
}
function New-LabGroup ($Name, $Scope, $Description) {
    if (-not (Get-ADGroup -Filter "Name -eq '$Name'")) {
        New-ADGroup -Name $Name -GroupScope $Scope -GroupCategory Security -Path $GroupsOU -Description $Description
        Write-Host "Created group $Name"
    }
}
function Add-LabMember ($Group, $Member) {
    if ((Get-ADGroupMember $Group).SamAccountName -notcontains $Member) {
        Add-ADGroupMember -Identity $Group -Members $Member
    }
}

# ---- Section 3: OUs ----
New-LabOU 'Huskarls' $DomainDN
foreach ($ou in 'Users', 'Groups', 'Workstations', 'Servers', 'Service Accounts', 'Disabled Users') { New-LabOU $ou $RootOU }
foreach ($dept in $Departments) { New-LabOU $dept $UsersOU }

# ---- Section 4: Global groups, one per department (who people ARE) ----
foreach ($dept in $Departments) {
    New-LabGroup "GG_$($dept -replace ' ', '')" Global "Everyone in $dept"
}

# ---- Section 5: Domain local groups, two per share (what a group CAN DO) ----
foreach ($share in $Shares) {
    New-LabGroup "DL_${share}_RW" DomainLocal "Modify access to the $share share"
    New-LabGroup "DL_${share}_RO" DomainLocal "Read only access to the $share share"
}

# ---- Section 6: Nest the global groups into the domain local groups ----
Add-LabMember 'DL_FootballOps_RW' 'GG_FootballOps'
Add-LabMember 'DL_Medical_RW'     'GG_Medical'
Add-LabMember 'DL_Scouting_RW'    'GG_Scouting'
Add-LabMember 'DL_Coaching_RW'    'GG_Coaching'
foreach ($dept in $Departments) { Add-LabMember 'DL_TeamShared_RW' "GG_$($dept -replace ' ', '')" }

Write-Host 'Structure ready' -ForegroundColor Green
